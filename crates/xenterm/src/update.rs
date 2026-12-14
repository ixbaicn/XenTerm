//! Update check, download and one-click install against the project's GitHub
//! Releases.
//!
//! The version *decision* lives in [`crate::version`]; this module turns the
//! release feed into a remote version string the spec understands (so a stable
//! build compares semver and a beta build compares its hash/timestamp), then
//! offers the one release asset that belongs to this platform and architecture.
//!
//! Network access is deliberately isolated here: the bridge runs the check and
//! the download on background threads, and a failure is a message, never a
//! startup blocker.
//!
//! Safety model for the one-click path:
//!
//! * the *check* is the only code that may pick a download URL; it is stored
//!   natively and [`start_update_download`] takes no arguments, so the UI can
//!   never hand this module an arbitrary URL (no SSRF, no arbitrary execution);
//! * a URL is accepted only from the official release download prefix and the
//!   asset name is sanitised before it becomes a file name;
//! * the download must stay HTTP-200, its length must equal the API `size` and,
//!   when GitHub reports a `digest`, its SHA-256 must match; a failed download
//!   deletes its partial file;
//! * [`install_update`] re-hashes the finished file before running it and only
//!   ever runs a package this module downloaded from that trusted URL.

use anyhow::{Context, Result};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::fs::{self, File};
use std::io::{BufReader, BufWriter, Read, Write};
use std::path::{Path, PathBuf};
#[cfg(not(any(target_os = "android", target_os = "ios")))]
use std::process::Command;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use crate::i18n::t;
use crate::version::{update_decision, Channel, UpdateDecision, VersionInfo, VERSION};

const RELEASES_URL: &str = "https://api.github.com/repos/ixbaicn/XenTerm/releases?per_page=30";
const USER_AGENT: &str = concat!("XenTerm/", env!("XT_VERSION"));
/// Every asset the updater is allowed to download lives under this prefix.
/// The GitHub API's `browser_download_url` for a release asset has exactly this
/// shape (`<tag>/<name>`), so a compromised feed cannot point the downloader at
/// another host.
const ASSET_DOWNLOAD_ROOT: &str = "https://github.com/ixbaicn/XenTerm/releases/download/";
/// The temporary directory [`start_update_download`] fills.
const DOWNLOAD_DIR_NAME: &str = "xenterm-update";
const DOWNLOAD_BUFFER: usize = 64 * 1024;

/// The outcome of one check, in the shape the UI shows.
#[derive(Debug, Clone)]
pub struct UpdateReport {
    pub current: String,
    pub latest: String,
    /// A newer build exists *and* this platform has an installable asset.
    pub available: bool,
    /// The release page, for the manual path.
    pub url: Option<String>,
    pub message: String,
    /// The single asset the one-click path may download; set only when
    /// `available` is true.
    pub download_url: Option<String>,
    pub asset_name: Option<String>,
    pub asset_size: Option<u64>,
    pub asset_sha256: Option<String>,
}

/// A version offered by the feed, before the spec comparison.
struct RemoteRelease {
    version: String,
    url: String,
    assets: Vec<RemoteAsset>,
}

/// One release asset as the GitHub API describes it.
#[derive(Debug, Clone, PartialEq, Eq)]
struct RemoteAsset {
    name: String,
    url: String,
    size: Option<u64>,
    /// Lower-case hex, when the API reported a `sha256:` digest.
    sha256: Option<String>,
}

impl RemoteAsset {
    fn from_json(asset: &Value) -> Option<Self> {
        Some(Self {
            name: asset.get("name")?.as_str()?.to_string(),
            url: asset.get("browser_download_url")?.as_str()?.to_string(),
            size: asset.get("size").and_then(Value::as_u64),
            sha256: asset
                .get("digest")
                .and_then(Value::as_str)
                .and_then(parse_sha256_digest),
        })
    }
}

fn assets_of(release: &Value) -> Vec<RemoteAsset> {
    release
        .get("assets")
        .and_then(Value::as_array)
        .map(|items| items.iter().filter_map(RemoteAsset::from_json).collect())
        .unwrap_or_default()
}

/// Parses GitHub's `digest` field (`sha256:<64 hex>`). Anything else — a
/// different algorithm, a truncated value, a missing field — is `None`, which
/// makes the caller skip the hash comparison instead of trusting a bad digest.
fn parse_sha256_digest(raw: &str) -> Option<String> {
    let hex = raw.strip_prefix("sha256:")?;
    if hex.len() != 64 || !hex.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        return None;
    }
    Some(hex.to_ascii_lowercase())
}

/// The platform a release asset is built for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HostPlatform {
    Windows,
    MacOs,
    Linux,
    Other,
}

/// The architecture a release asset is built for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HostArch {
    X86_64,
    Aarch64,
    Other,
}

/// The (platform, architecture) pair the running build belongs to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct UpdateTarget {
    pub platform: HostPlatform,
    pub arch: HostArch,
}

impl UpdateTarget {
    pub fn host() -> Self {
        let platform = if cfg!(target_os = "windows") {
            HostPlatform::Windows
        } else if cfg!(target_os = "macos") {
            HostPlatform::MacOs
        } else if cfg!(target_os = "linux") {
            HostPlatform::Linux
        } else {
            HostPlatform::Other
        };
        let arch = if cfg!(target_arch = "x86_64") {
            HostArch::X86_64
        } else if cfg!(target_arch = "aarch64") {
            HostArch::Aarch64
        } else {
            HostArch::Other
        };
        Self { platform, arch }
    }

    /// The asset names to look for, in preference order. The list mirrors
    /// `apps/xenterm/tool/package_desktop.sh` and the release workflow:
    ///
    /// * Windows x86_64 ships a per-machine MSI next to the portable zip; the
    ///   MSI is the only format that can install itself, so it is the one picked.
    /// * macOS ships a zip containing `XenTerm.app` (a `.dmg` is accepted too in
    ///   case a future release adds one).
    /// * Linux ships a tar.gz with `install-linux.sh` inside (a `.deb` or an
    ///   AppImage is accepted if a future release adds one).
    ///
    /// A platform/architecture pair with no published artifact returns an empty
    /// list, so the caller reports "download it manually" instead of guessing.
    fn asset_names(self, version: &str) -> Vec<String> {
        let Some(version) = asset_version(version) else {
            return Vec::new();
        };
        let stem = format!("xenterm-{version}");
        match (self.platform, self.arch) {
            (HostPlatform::Windows, HostArch::X86_64) => {
                vec![format!("{stem}-windows-x86_64.msi")]
            }
            (HostPlatform::MacOs, HostArch::X86_64) => vec![
                format!("{stem}-macos-x86_64-desktop.zip"),
                format!("{stem}-macos-x86_64.dmg"),
            ],
            (HostPlatform::MacOs, HostArch::Aarch64) => vec![
                format!("{stem}-macos-aarch64-desktop.zip"),
                format!("{stem}-macos-aarch64.dmg"),
            ],
            (HostPlatform::Linux, HostArch::X86_64) => vec![
                format!("{stem}-linux-x86_64-desktop.tar.gz"),
                format!("{stem}-linux-x86_64.deb"),
                format!("{stem}-linux-x86_64.AppImage"),
            ],
            (HostPlatform::Linux, HostArch::Aarch64) => vec![
                format!("{stem}-linux-aarch64-desktop.tar.gz"),
                format!("{stem}-linux-aarch64.deb"),
                format!("{stem}-linux-aarch64.AppImage"),
            ],
            _ => Vec::new(),
        }
    }
}

/// The `version` component inside release asset names: `vX.Y.Z` for a stable
/// tag and `beta-<hash7>` for the rolling beta release.
fn asset_version(version: &str) -> Option<String> {
    let info = VersionInfo::parse(version)?;
    match info.channel {
        Channel::Stable => {
            let (major, minor, patch) = info.semver()?;
            Some(format!("v{major}.{minor}.{patch}"))
        }
        Channel::Beta => Some(format!("beta-{}", info.hash()?)),
        Channel::Alpha | Channel::Dev => None,
    }
}

fn trusted_asset_url(url: &str) -> bool {
    url.starts_with(ASSET_DOWNLOAD_ROOT)
        && url.bytes().all(|byte| byte.is_ascii_graphic())
        && url
            .strip_prefix(ASSET_DOWNLOAD_ROOT)
            .is_some_and(|rest| rest.contains('/') && !rest.contains(".."))
}

/// Picks the one asset for `target`, if the release published one under a URL
/// the downloader accepts.
fn choose_asset<'a>(
    assets: &'a [RemoteAsset],
    version: &str,
    target: UpdateTarget,
) -> Option<&'a RemoteAsset> {
    for name in target.asset_names(version) {
        if let Some(asset) = assets.iter().find(|asset| asset.name == name) {
            return trusted_asset_url(&asset.url).then_some(asset);
        }
    }
    None
}

/// What to show for one comparison: the download plan when there is one, and a
/// message that never pretends an update can be installed when it cannot.
struct UpdateOffer {
    available: bool,
    message: String,
    asset: Option<RemoteAsset>,
}

fn offer(remote: &RemoteRelease, decision: UpdateDecision, target: UpdateTarget) -> UpdateOffer {
    match decision {
        UpdateDecision::Update => match choose_asset(&remote.assets, &remote.version, target) {
            Some(asset) => UpdateOffer {
                available: true,
                message: t("发现新版本", "a newer version is available").to_string(),
                asset: Some(asset.clone()),
            },
            None => UpdateOffer {
                available: false,
                message: no_installable_asset_message(),
                asset: None,
            },
        },
        UpdateDecision::Current => UpdateOffer {
            available: false,
            message: t("当前已是最新版本", "you are running the latest version").to_string(),
            asset: None,
        },
        UpdateDecision::Skew => UpdateOffer {
            available: false,
            message: t(
                "远端版本比当前构建旧，已忽略",
                "the remote build is older than this one; ignored",
            )
            .to_string(),
            asset: None,
        },
        UpdateDecision::Disabled => UpdateOffer {
            available: false,
            message: t(
                "该构建不参与更新比较",
                "this build does not take part in update comparison",
            )
            .to_string(),
            asset: None,
        },
    }
}

fn no_installable_asset_message() -> String {
    t(
        "无可用安装包，请手动下载",
        "no installable package for this system; download it manually",
    )
    .to_string()
}

fn releases(agent: &ureq::Agent) -> Result<Vec<Value>> {
    let body = agent
        .get(RELEASES_URL)
        .set("User-Agent", USER_AGENT)
        .set("Accept", "application/vnd.github+json")
        .call()
        .context(t(
            "无法访问 GitHub Releases",
            "cannot reach GitHub Releases",
        ))?
        .into_string()
        .context(t("无法读取更新信息", "cannot read update information"))?;
    let parsed: Value = serde_json::from_str(&body).context(t(
        "GitHub Releases 返回了无法解析的数据",
        "GitHub Releases returned unreadable data",
    ))?;
    parsed.as_array().cloned().ok_or_else(|| {
        anyhow::anyhow!(
            "{}",
            t(
                "GitHub Releases 返回了非列表数据",
                "GitHub Releases returned a non-list payload"
            )
        )
    })
}

/// Pick the release that belongs to the running build's channel.
///
/// Stable releases are tagged `vX.Y.Z`; the rolling beta release is tagged
/// `beta` with a `Beta (<full xt version>)` title. A fork or a build without a
/// release feed simply reports "no update information" rather than guessing.
fn select_release(releases: &[Value], channel: Channel) -> Option<RemoteRelease> {
    match channel {
        Channel::Stable => releases.iter().find_map(|release| {
            if release.get("draft").and_then(Value::as_bool) == Some(true)
                || release.get("prerelease").and_then(Value::as_bool) == Some(true)
            {
                return None;
            }
            let tag = release.get("tag_name")?.as_str()?;
            let triple = tag.strip_prefix('v')?;
            let mut parts = triple.split('.');
            let (major, minor, patch) = (parts.next()?, parts.next()?, parts.next()?);
            if parts.next().is_some()
                || [major, minor, patch]
                    .iter()
                    .any(|part| part.is_empty() || !part.bytes().all(|b| b.is_ascii_digit()))
            {
                return None;
            }
            Some(RemoteRelease {
                version: format!("xt-v{triple}"),
                url: release.get("html_url")?.as_str()?.to_string(),
                assets: assets_of(release),
            })
        }),
        Channel::Beta => releases.iter().find_map(|release| {
            if release.get("draft").and_then(Value::as_bool) == Some(true)
                || release.get("prerelease").and_then(Value::as_bool) != Some(true)
                || release.get("tag_name").and_then(Value::as_str) != Some("beta")
            {
                return None;
            }
            // The rolling beta release title carries the exact version string
            // baked into the artifacts (`Beta (xt-beta-<hash>-T<timestamp>)`),
            // so the comparison never guesses a build identity from the
            // publish time.
            let title = release.get("name").and_then(Value::as_str)?;
            let version = title.strip_prefix("Beta (")?.strip_suffix(')')?;
            if VersionInfo::parse(version)?.channel != Channel::Beta {
                return None;
            }
            Some(RemoteRelease {
                version: version.to_string(),
                url: release.get("html_url")?.as_str()?.to_string(),
                assets: assets_of(release),
            })
        }),
        Channel::Alpha | Channel::Dev => None,
    }
}

/// Runs one update check. The error string is already user-facing.
///
/// The check also records the one downloadable asset it just offered, so
/// [`start_update_download`] cannot be pointed anywhere else.
pub fn check_for_update() -> Result<UpdateReport, String> {
    let report = check_for_update_inner();
    match &report {
        Ok(report) => {
            let plan = match (&report.download_url, &report.asset_name) {
                (Some(url), Some(asset_name)) if report.available => Some(UpdatePlan {
                    url: url.clone(),
                    asset_name: asset_name.clone(),
                    size: report.asset_size,
                    sha256: report.asset_sha256.clone(),
                }),
                _ => None,
            };
            set_plan(plan);
        }
        Err(_) => set_plan(None),
    }
    report
}

fn check_for_update_inner() -> Result<UpdateReport, String> {
    let current = VersionInfo::parse(VERSION).ok_or_else(|| {
        t(
            "当前版本号无法解析，跳过更新检查",
            "the running version cannot be parsed; skipping the update check",
        )
        .to_string()
    })?;
    if matches!(current.channel, Channel::Alpha | Channel::Dev) {
        return Ok(UpdateReport {
            current: VERSION.to_string(),
            latest: String::new(),
            available: false,
            url: None,
            message: t(
                "alpha/dev 构建不提供更新检查",
                "alpha/dev builds do not check for updates",
            )
            .to_string(),
            download_url: None,
            asset_name: None,
            asset_size: None,
            asset_sha256: None,
        });
    }

    let agent = ureq::AgentBuilder::new()
        .timeout(Duration::from_secs(15))
        .build();
    let list = releases(&agent).map_err(|error| format!("{error:#}"))?;
    let remote = select_release(&list, current.channel).ok_or_else(|| {
        t(
            "没有找到匹配当前通道的发布版本",
            "no release matches this build's channel",
        )
        .to_string()
    })?;
    let decision = update_decision(VERSION, &remote.version).ok_or_else(|| {
        t(
            "远端版本号无法解析，跳过更新检查",
            "the remote version cannot be parsed; skipping the update check",
        )
        .to_string()
    })?;
    let offer = offer(&remote, decision, UpdateTarget::host());
    let download_url = offer.asset.as_ref().map(|asset| asset.url.clone());
    let asset_name = offer.asset.as_ref().map(|asset| asset.name.clone());
    let asset_size = offer.asset.as_ref().and_then(|asset| asset.size);
    let asset_sha256 = offer.asset.as_ref().and_then(|asset| asset.sha256.clone());
    Ok(UpdateReport {
        current: VERSION.to_string(),
        latest: remote.version,
        available: offer.available,
        url: Some(remote.url),
        message: offer.message,
        download_url,
        asset_name,
        asset_size,
        asset_sha256,
    })
}

// ── Download plan and state ────────────────────────────────────────────────

/// The exact asset the last check offered. This is the *only* source of a
/// download URL; the FFI entry point takes no arguments.
#[derive(Debug, Clone)]
struct UpdatePlan {
    url: String,
    asset_name: String,
    size: Option<u64>,
    sha256: Option<String>,
}

static PLAN: OnceLock<Mutex<Option<UpdatePlan>>> = OnceLock::new();

fn plan_store() -> &'static Mutex<Option<UpdatePlan>> {
    PLAN.get_or_init(|| Mutex::new(None))
}

fn set_plan(plan: Option<UpdatePlan>) {
    let mut stored = plan_store()
        .lock()
        .unwrap_or_else(|poison| poison.into_inner());
    *stored = plan;
}

fn current_plan() -> Option<UpdatePlan> {
    plan_store()
        .lock()
        .unwrap_or_else(|poison| poison.into_inner())
        .clone()
}

/// The life-cycle the UI polls: `idle` → `downloading` → `ready` / `failed`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum DownloadState {
    Idle,
    Downloading,
    Ready,
    Failed,
}

impl DownloadState {
    fn name(self) -> &'static str {
        match self {
            Self::Idle => "idle",
            Self::Downloading => "downloading",
            Self::Ready => "ready",
            Self::Failed => "failed",
        }
    }
}

impl Default for DownloadState {
    fn default() -> Self {
        Self::Idle
    }
}

/// Everything the status endpoint and the installer need about the download.
#[derive(Debug, Default)]
struct DownloadStatus {
    state: DownloadState,
    /// Advertised size; 0 while unknown.
    total: u64,
    path: Option<PathBuf>,
    error: Option<String>,
    /// The plan captured when the download started, so a later check cannot
    /// swap the file the installer should verify.
    asset_name: String,
    sha256: Option<String>,
}

static DOWNLOAD_STATUS: OnceLock<Mutex<DownloadStatus>> = OnceLock::new();
static DOWNLOADED_BYTES: AtomicU64 = AtomicU64::new(0);

fn download_status() -> &'static Mutex<DownloadStatus> {
    DOWNLOAD_STATUS.get_or_init(|| Mutex::new(DownloadStatus::default()))
}

fn update_dir() -> PathBuf {
    std::env::temp_dir().join(DOWNLOAD_DIR_NAME)
}

/// A file name taken from a release asset must be a plain single path segment:
/// no separators, no traversal, no control characters.
fn safe_asset_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 255
        && !name.contains('/')
        && !name.contains('\\')
        && !name.contains("..")
        && name
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'-' | b'_'))
}

fn set_download_failed(error: String) {
    DOWNLOADED_BYTES.store(0, Ordering::SeqCst);
    let mut status = download_status()
        .lock()
        .unwrap_or_else(|poison| poison.into_inner());
    status.state = DownloadState::Failed;
    status.error = Some(error);
    status.path = None;
}

/// Starts downloading the asset the last check offered into
/// `<temp>/xenterm-update/` on a background thread. No URL is accepted from the
/// caller on purpose.
pub fn start_update_download() -> Result<(), String> {
    let plan = current_plan().ok_or_else(|| {
        let message = t(
            "尚未检查到可下载的更新包，请先检查更新",
            "there is no downloadable update yet; check for updates first",
        )
        .to_string();
        set_download_failed(message.clone());
        message
    })?;
    if !trusted_asset_url(&plan.url) || !safe_asset_name(&plan.asset_name) {
        let message = t(
            "更新包来源校验失败，已拒绝下载",
            "the update asset failed its source check; the download was refused",
        )
        .to_string();
        set_download_failed(message.clone());
        return Err(message);
    }
    {
        let status = download_status()
            .lock()
            .unwrap_or_else(|poison| poison.into_inner());
        if status.state == DownloadState::Downloading {
            return Err(t(
                "正在下载更新包，请稍候",
                "an update download is already running",
            )
            .to_string());
        }
    }

    DOWNLOADED_BYTES.store(0, Ordering::SeqCst);
    {
        let mut status = download_status()
            .lock()
            .unwrap_or_else(|poison| poison.into_inner());
        status.state = DownloadState::Downloading;
        status.total = plan.size.unwrap_or(0);
        status.path = None;
        status.error = None;
        status.asset_name = plan.asset_name.clone();
        status.sha256 = plan.sha256.clone();
    }

    let directory = update_dir();
    std::thread::Builder::new()
        .name("xenterm-update-download".to_string())
        .spawn(move || run_download(plan, directory))
        .map_err(|error| {
            let message = format!(
                "{}: {error}",
                t(
                    "无法启动下载线程",
                    "cannot start the update download thread"
                )
            );
            set_download_failed(message.clone());
            message
        })?;
    Ok(())
}

/// The download state as JSON: `{"state","received","total","path","error"}`.
/// This never fails; a missing path/error is `null` and an unknown total is 0.
pub fn update_download_status() -> String {
    let status = download_status()
        .lock()
        .unwrap_or_else(|poison| poison.into_inner());
    status_json(
        status.state,
        DOWNLOADED_BYTES.load(Ordering::SeqCst),
        status.total,
        status.path.as_deref().and_then(Path::to_str),
        status.error.as_deref(),
    )
}

/// Pure serialisation of one status snapshot, so the state machine is testable
/// without touching the network or the globals.
fn status_json(
    state: DownloadState,
    received: u64,
    total: u64,
    path: Option<&str>,
    error: Option<&str>,
) -> String {
    json!({
        "state": state.name(),
        "received": received,
        "total": total,
        "path": path,
        "error": error,
    })
    .to_string()
}

fn run_download(plan: UpdatePlan, directory: PathBuf) {
    // Never reuse yesterday's file: a stale package must not be installable.
    let _ = fs::remove_dir_all(&directory);
    if let Err(error) = fs::create_dir_all(&directory) {
        set_download_failed(format!(
            "{}: {error}",
            t(
                "无法创建更新临时目录",
                "cannot create the update temporary directory"
            )
        ));
        return;
    }
    let file_path = directory.join(&plan.asset_name);
    match download_to_file(&plan, &file_path) {
        Ok(size) => {
            DOWNLOADED_BYTES.store(size, Ordering::SeqCst);
            let mut status = download_status()
                .lock()
                .unwrap_or_else(|poison| poison.into_inner());
            status.state = DownloadState::Ready;
            status.total = size;
            status.path = Some(file_path);
            status.error = None;
        }
        Err(error) => {
            let _ = fs::remove_file(&file_path);
            set_download_failed(error);
        }
    }
}

fn download_to_file(plan: &UpdatePlan, file_path: &Path) -> Result<u64, String> {
    let agent = ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(15))
        .timeout_read(Duration::from_secs(120))
        .build();
    let response = agent
        .get(&plan.url)
        .set("User-Agent", USER_AGENT)
        .set("Accept", "application/octet-stream")
        .call()
        .map_err(|error| {
            format!(
                "{}: {error}",
                t("下载请求失败", "the download request failed")
            )
        })?;
    let status = response.status();
    if status != 200 {
        return Err(format!(
            "{}: HTTP {status}",
            t("更新包下载失败", "the update download failed")
        ));
    }
    // A Content-Length header makes the progress bar useful even when the API
    // did not report a size.
    if let Some(total) = response
        .header("Content-Length")
        .and_then(|value| value.parse::<u64>().ok())
    {
        let mut download = download_status()
            .lock()
            .unwrap_or_else(|poison| poison.into_inner());
        if download.total == 0 {
            download.total = total;
        }
    }

    let mut reader = response.into_reader();
    let file = File::create(file_path).map_err(|error| {
        format!(
            "{}: {error}",
            t("无法创建更新文件", "cannot create the update file")
        )
    })?;
    let mut writer = BufWriter::new(file);
    let mut hasher = Sha256::new();
    let mut received: u64 = 0;
    let mut buffer = vec![0u8; DOWNLOAD_BUFFER];
    loop {
        let read = reader.read(&mut buffer).map_err(|error| {
            format!(
                "{}: {error}",
                t("读取更新包时出错", "cannot read the update package")
            )
        })?;
        if read == 0 {
            break;
        }
        received += read as u64;
        if let Some(expected) = plan.size {
            if received > expected {
                return Err(format!(
                    "{}: {} > {}",
                    t(
                        "更新包比发布信息更大，已中止",
                        "the package is larger than the release metadata says; aborted"
                    ),
                    received,
                    expected
                ));
            }
        }
        writer.write_all(&buffer[..read]).map_err(|error| {
            format!(
                "{}: {error}",
                t("写入更新文件失败", "cannot write the update file")
            )
        })?;
        hasher.update(&buffer[..read]);
        DOWNLOADED_BYTES.store(received, Ordering::SeqCst);
    }
    writer.flush().map_err(|error| {
        format!(
            "{}: {error}",
            t("写入更新文件失败", "cannot write the update file")
        )
    })?;
    writer.get_ref().sync_all().map_err(|error| {
        format!(
            "{}: {error}",
            t("刷新更新文件失败", "cannot flush the update file")
        )
    })?;
    drop(writer);

    if let Some(expected) = plan.size {
        if received != expected {
            return Err(format!(
                "{}: {} != {}",
                t(
                    "更新包大小校验失败",
                    "the update package length does not match the release metadata"
                ),
                received,
                expected
            ));
        }
    }
    let actual = hex_digest(&hasher.finalize());
    if let Some(expected) = &plan.sha256 {
        if !actual.eq_ignore_ascii_case(expected) {
            return Err(format!(
                "{}: {} != {}",
                t(
                    "更新包 SHA-256 校验失败",
                    "the update package SHA-256 does not match the release digest"
                ),
                actual,
                expected
            ));
        }
    }
    Ok(received)
}

// ── Install ────────────────────────────────────────────────────────────────

/// Installs the downloaded package with the platform's native mechanism and
/// returns the line the UI shows.
///
/// The finished file is re-hashed first: a file replaced on disk between the
/// download and the install (or a half-written file) is never executed.
pub fn install_update() -> Result<String, String> {
    let (asset_name, path, sha256) = {
        let status = download_status()
            .lock()
            .unwrap_or_else(|poison| poison.into_inner());
        if status.state != DownloadState::Ready {
            return Err(t(
                "没有已下载的更新包，请先下载",
                "there is no downloaded update yet; download it first",
            )
            .to_string());
        }
        let path = status.path.clone().ok_or_else(|| {
            t(
                "更新包路径缺失，请重新下载",
                "the downloaded package has no path; download it again",
            )
            .to_string()
        })?;
        (status.asset_name.clone(), path, status.sha256.clone())
    };
    if !safe_asset_name(&asset_name) {
        return Err(t(
            "更新包文件名不安全，已拒绝安装",
            "the update asset name is unsafe; the install was refused",
        )
        .to_string());
    }
    ensure_downloaded_file(&path, &asset_name)?;
    if let Some(expected) = sha256 {
        let actual = sha256_file(&path)?;
        if !actual.eq_ignore_ascii_case(&expected) {
            let _ = fs::remove_file(&path);
            set_download_failed(
                t(
                    "更新包安装前校验失败，已删除文件，请重新下载",
                    "the package failed its pre-install hash check; the file was removed, download it again",
                )
                .to_string(),
            );
            return Err(t(
                "更新包安装前校验失败，已删除文件，请重新下载",
                "the package failed its pre-install hash check; the file was removed, download it again",
            )
            .to_string());
        }
    }
    install_asset(&path, &asset_name)
}

/// The download must still exist and must be the file the updater wrote, not a
/// path planted anywhere else.
fn ensure_downloaded_file(path: &Path, asset_name: &str) -> Result<(), String> {
    let directory = update_dir();
    let canonical_dir = fs::canonicalize(&directory).map_err(|_| {
        t(
            "更新临时目录不存在，请重新下载",
            "the update temporary directory is gone; download again",
        )
        .to_string()
    })?;
    let canonical = fs::canonicalize(path).map_err(|_| {
        t(
            "更新包文件不存在，请重新下载",
            "the downloaded update file is missing; download again",
        )
        .to_string()
    })?;
    if canonical.parent() != Some(canonical_dir.as_path()) {
        return Err(t(
            "更新包不在受信任的临时目录中，已拒绝安装",
            "the update file is outside the trusted temporary directory; the install was refused",
        )
        .to_string());
    }
    if canonical.file_name().and_then(|name| name.to_str()) != Some(asset_name) {
        return Err(t(
            "更新包文件名与检查结果不一致，已拒绝安装",
            "the update file name does not match the checked asset; the install was refused",
        )
        .to_string());
    }
    Ok(())
}

#[cfg(target_os = "windows")]
fn install_asset(path: &Path, asset_name: &str) -> Result<String, String> {
    install_windows(path, asset_name)
}

#[cfg(target_os = "macos")]
fn install_asset(path: &Path, asset_name: &str) -> Result<String, String> {
    install_macos(path, asset_name)
}

#[cfg(target_os = "linux")]
fn install_asset(path: &Path, asset_name: &str) -> Result<String, String> {
    install_linux(path, asset_name)
}

#[cfg(not(any(target_os = "windows", target_os = "macos", target_os = "linux")))]
fn install_asset(_path: &Path, _asset_name: &str) -> Result<String, String> {
    Err(t(
        "当前平台不支持自动安装更新，请手动下载",
        "this platform cannot install updates automatically; download it manually",
    )
    .to_string())
}

#[cfg(target_os = "windows")]
fn install_windows(path: &Path, asset_name: &str) -> Result<String, String> {
    if !asset_name.to_ascii_lowercase().ends_with(".msi") {
        return Err(t(
            "下载的更新包不是 Windows MSI 安装包，请到发布页手动安装",
            "the downloaded package is not a Windows MSI installer; install it from the release page manually",
        )
        .to_string());
    }
    // `/passive` keeps the installer's progress UI visible; `/qn` would hide it.
    // The app exits right after this returns so the MSI can replace its files.
    Command::new("msiexec")
        .arg("/i")
        .arg(path)
        .args(["/passive", "/norestart"])
        .spawn()
        .map_err(|error| {
            format!(
                "{}: {error}",
                t(
                    "无法启动 Windows 安装程序",
                    "cannot start the Windows installer"
                )
            )
        })?;
    Ok(t(
        "已启动 Windows 安装程序；XenTerm 即将退出以便替换文件，安装完成后请重新打开",
        "the Windows installer has started; XenTerm will exit so the installer can replace its files; reopen it after the installation finishes",
    )
    .to_string())
}

#[cfg(target_os = "macos")]
fn install_macos(path: &Path, asset_name: &str) -> Result<String, String> {
    let lower = asset_name.to_ascii_lowercase();
    if lower.ends_with(".dmg") {
        open_with_app("open", path)?;
        return Ok(t(
            "已打开 macOS 安装镜像，请把 XenTerm 拖入“应用程序”文件夹后重新打开",
            "the macOS disk image is open; drag XenTerm into Applications and reopen it",
        )
        .to_string());
    }
    if !lower.ends_with(".zip") {
        return Err(t(
            "下载的更新包不是 macOS 的 zip/dmg，请到发布页手动安装",
            "the downloaded package is neither the macOS zip nor a dmg; install it from the release page manually",
        )
        .to_string());
    }
    let extract_dir = update_dir().join("extract");
    let _ = fs::remove_dir_all(&extract_dir);
    fs::create_dir_all(&extract_dir).map_err(|error| {
        format!(
            "{}: {error}",
            t("无法创建解压目录", "cannot create the extraction directory")
        )
    })?;
    let status = Command::new("ditto")
        .args(["-x", "-k"])
        .arg(path)
        .arg(&extract_dir)
        .status()
        .map_err(|error| {
            format!(
                "{}: {error}",
                t("无法解压 macOS 更新包", "cannot extract the macOS update")
            )
        })?;
    if !status.success() {
        return Err(t(
            "解压 macOS 更新包失败，请到发布页手动安装",
            "extracting the macOS update failed; install it from the release page manually",
        )
        .to_string());
    }
    let new_app = find_app_bundle(&extract_dir).ok_or_else(|| {
        t(
            "更新包里没有找到 XenTerm.app，请到发布页手动安装",
            "the update archive does not contain XenTerm.app; install it from the release page manually",
        )
        .to_string()
    })?;

    let Some(current_app) = std::env::current_exe()
        .ok()
        .and_then(|exe| app_bundle_from_exe(&exe))
    else {
        reveal_in_finder(&new_app);
        return Ok(manual_drag_message(&new_app));
    };
    let in_applications = current_app.starts_with("/Applications");
    if !in_applications || !parent_is_writable(&current_app) {
        reveal_in_finder(&new_app);
        return Ok(manual_drag_message(&new_app));
    }
    replace_app_bundle(&new_app, &current_app)?;
    Ok(format!(
        "{} {} · {}",
        t("已替换", "replaced"),
        current_app.display(),
        t(
            "请重新打开 XenTerm 完成更新",
            "reopen XenTerm to finish the update"
        )
    ))
}

/// Finds the outermost `.app` directory an executable lives in. macOS bundles
/// are `Foo.app/Contents/MacOS/foo`, so an ancestor is the bundle root. Only
/// the macOS installer uses it at runtime; the unit test covers it on any host.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn app_bundle_from_exe(exe: &Path) -> Option<PathBuf> {
    exe.ancestors()
        .find(|ancestor| {
            ancestor
                .extension()
                .is_some_and(|extension| extension == "app")
        })
        .map(Path::to_path_buf)
}

#[cfg(target_os = "macos")]
fn find_app_bundle(directory: &Path) -> Option<PathBuf> {
    find_app_bundle_at(directory, 0)
}

#[cfg(target_os = "macos")]
fn find_app_bundle_at(directory: &Path, depth: u8) -> Option<PathBuf> {
    if let Ok(entries) = fs::read_dir(directory) {
        for entry in entries.flatten() {
            let path = entry.path();
            if !path.is_dir() {
                continue;
            }
            if path.extension().is_some_and(|extension| extension == "app") {
                return Some(path);
            }
            if depth < 2 {
                if let Some(found) = find_app_bundle_at(&path, depth + 1) {
                    return Some(found);
                }
            }
        }
    }
    None
}

#[cfg(target_os = "macos")]
fn manual_drag_message(new_app: &Path) -> String {
    format!(
        "{} {} · {}",
        t(
            "已将解压后的 XenTerm.app 显示在访达中：",
            "the extracted XenTerm.app has been revealed in Finder:"
        ),
        new_app.display(),
        t(
            "请把它拖入“应用程序”文件夹后重新打开",
            "drag it into Applications and reopen it"
        )
    )
}

#[cfg(target_os = "macos")]
fn reveal_in_finder(path: &Path) {
    let _ = Command::new("open").arg("-R").arg(path).spawn();
}

#[cfg(target_os = "macos")]
fn open_with_app(app: &str, path: &Path) -> Result<(), String> {
    Command::new(app).arg(path).spawn().map_err(|error| {
        format!(
            "{}: {error}",
            t("无法打开更新文件", "cannot open the update file")
        )
    })?;
    Ok(())
}

#[cfg(target_os = "macos")]
fn parent_is_writable(app: &Path) -> bool {
    let Some(parent) = app.parent() else {
        return false;
    };
    let probe = parent.join(".xenterm-update-write-test");
    match File::create(&probe) {
        Ok(_) => {
            let _ = fs::remove_file(&probe);
            true
        }
        Err(_) => false,
    }
}

/// Replaces the running bundle, keeping a backup that is restored if the copy
/// fails half-way (so a failed update never leaves the user without an app).
#[cfg(target_os = "macos")]
fn replace_app_bundle(new_app: &Path, target: &Path) -> Result<(), String> {
    let backup = update_dir().join("backup-XenTerm.app");
    let _ = fs::remove_dir_all(&backup);
    if target.exists() {
        let status = Command::new("ditto")
            .arg(target)
            .arg(&backup)
            .status()
            .map_err(|error| {
                format!(
                    "{}: {error}",
                    t("无法备份当前应用", "cannot back up the running app")
                )
            })?;
        if !status.success() {
            return Err(t(
                "无法备份当前应用，已取消更新",
                "backing up the running app failed; the update was cancelled",
            )
            .to_string());
        }
    }
    let installed = (|| -> Result<(), String> {
        if target.exists() {
            fs::remove_dir_all(target).map_err(|error| {
                format!(
                    "{}: {error}",
                    t(
                        "无法移除旧版本应用",
                        "cannot remove the previous app bundle"
                    )
                )
            })?;
        }
        let status = Command::new("ditto")
            .arg(new_app)
            .arg(target)
            .status()
            .map_err(|error| {
                format!(
                    "{}: {error}",
                    t("无法复制新版本应用", "cannot copy the new app bundle")
                )
            })?;
        if !status.success() {
            return Err(t(
                "复制新版本应用失败，已回滚",
                "copying the new app bundle failed; rolled back",
            )
            .to_string());
        }
        Ok(())
    })();
    match installed {
        Ok(()) => {
            let _ = fs::remove_dir_all(&backup);
            Ok(())
        }
        Err(error) => {
            let _ = fs::remove_dir_all(target);
            if backup.exists() {
                let _ = Command::new("ditto").arg(&backup).arg(target).status();
            }
            Err(error)
        }
    }
}

#[cfg(target_os = "linux")]
fn install_linux(path: &Path, asset_name: &str) -> Result<String, String> {
    let lower = asset_name.to_ascii_lowercase();
    if lower.ends_with(".deb") {
        return install_deb(path);
    }
    if lower.ends_with(".appimage") {
        return install_appimage(path);
    }
    if lower.ends_with(".tar.gz") || lower.ends_with(".tgz") {
        return install_tarball(path);
    }
    Err(t(
        "下载的更新包不是 Linux 安装包（tar.gz/.deb/AppImage），请到发布页手动安装",
        "the downloaded package is not a Linux package (tar.gz/.deb/AppImage); install it from the release page manually",
    )
    .to_string())
}

/// Where a Linux install should land: the user's own prefix when the running
/// copy lives under `$HOME`, the system prefix through `pkexec` otherwise.
#[cfg(target_os = "linux")]
#[derive(Debug, PartialEq, Eq)]
enum LinuxInstallMode {
    User,
    System(Option<PathBuf>),
}

#[cfg(target_os = "linux")]
fn linux_install_mode() -> LinuxInstallMode {
    let Ok(exe) = std::env::current_exe() else {
        return LinuxInstallMode::User;
    };
    let home = std::env::var_os("HOME").map(PathBuf::from);
    linux_install_mode_for(&exe, home.as_deref())
}

/// The installer script's own layout is `<prefix>/lib/xenterm/app/xenterm`;
/// recovering that prefix lets a system install upgrade the existing copy
/// instead of dropping a second one under `/usr/local`.
#[cfg(target_os = "linux")]
fn installed_prefix(exe: &Path) -> Option<PathBuf> {
    let app = exe.parent()?;
    if app.file_name()? != "app" {
        return None;
    }
    let name = app.parent()?;
    if name.file_name()? != "xenterm" {
        return None;
    }
    let lib = name.parent()?;
    if lib.file_name()? != "lib" {
        return None;
    }
    lib.parent().map(Path::to_path_buf)
}

#[cfg(target_os = "linux")]
fn linux_install_mode_for(exe: &Path, home: Option<&Path>) -> LinuxInstallMode {
    if let Some(home) = home {
        if exe.starts_with(home) {
            // A per-user install (and a portable copy under the home directory)
            // never needs a root prompt.
            return LinuxInstallMode::User;
        }
    }
    if let Some(prefix) = installed_prefix(exe) {
        return LinuxInstallMode::System(Some(prefix));
    }
    if exe.starts_with("/usr") || exe.starts_with("/opt") {
        return LinuxInstallMode::System(None);
    }
    LinuxInstallMode::User
}

#[cfg(target_os = "linux")]
fn install_tarball(archive: &Path) -> Result<String, String> {
    let extract_dir = update_dir().join("extract");
    let _ = fs::remove_dir_all(&extract_dir);
    fs::create_dir_all(&extract_dir).map_err(|error| {
        format!(
            "{}: {error}",
            t("无法创建解压目录", "cannot create the extraction directory")
        )
    })?;
    let status = Command::new("tar")
        .arg("-xzf")
        .arg(archive)
        .arg("-C")
        .arg(&extract_dir)
        .status()
        .map_err(|error| {
            format!(
                "{}: {error}",
                t("无法解压 Linux 更新包", "cannot extract the Linux update")
            )
        })?;
    if !status.success() {
        return Err(t(
            "解压 Linux 更新包失败，请到发布页手动安装",
            "extracting the Linux update failed; install it from the release page manually",
        )
        .to_string());
    }
    let script = find_install_script(&extract_dir).ok_or_else(|| {
        t(
            "更新包里没有找到 install-linux.sh，请到发布页手动安装",
            "the update archive does not contain install-linux.sh; install it from the release page manually",
        )
        .to_string()
    })?;

    let mode = linux_install_mode();
    // A per-user install may have used a custom --prefix; reuse the prefix the
    // running copy came from so the update replaces it instead of adding a
    // second copy under ~/.local.
    let current_prefix = std::env::current_exe()
        .ok()
        .and_then(|exe| installed_prefix(&exe));
    let mut command = match &mode {
        LinuxInstallMode::User => {
            let mut command = Command::new("bash");
            command.arg(&script);
            match &current_prefix {
                Some(prefix) => {
                    command.arg("--prefix").arg(prefix);
                }
                None => {
                    command.arg("--user");
                }
            }
            command
        }
        LinuxInstallMode::System(prefix) => {
            let mut command = Command::new("pkexec");
            command.arg("bash").arg(&script);
            if let Some(prefix) = prefix {
                command.arg("--prefix").arg(prefix);
            }
            command
        }
    };
    let output = command.output().map_err(|error| {
        if error.kind() == std::io::ErrorKind::NotFound && mode != LinuxInstallMode::User {
            format!(
                "{}: {}",
                t(
                    "未找到 pkexec（polkit），无法提权运行安装脚本；请手动运行",
                    "pkexec (polkit) is not available, so the installer cannot be elevated; run it manually:"
                ),
                script.display()
            )
        } else {
            format!(
                "{}: {error}",
                t("无法运行安装脚本", "cannot run the installer script")
            )
        }
    })?;
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        let last_line = stderr
            .lines()
            .rev()
            .find(|line| !line.trim().is_empty())
            .unwrap_or("")
            .trim();
        let detail = truncate_detail(last_line, 300);
        let hint = format!(
            "{} {}",
            t(
                "安装脚本执行失败，请手动运行更新包内的 install-linux.sh",
                "the installer script failed; run install-linux.sh from the update archive manually"
            ),
            script.display()
        );
        return Err(if detail.is_empty() {
            hint
        } else {
            format!("{hint} · {detail}")
        });
    }
    Ok(match mode {
        LinuxInstallMode::User => t(
            "已更新到当前用户目录，请重启 XenTerm 完成更新",
            "the update was installed under your user directory; restart XenTerm to finish",
        ),
        LinuxInstallMode::System(_) => t(
            "已通过系统安装脚本更新，请重启 XenTerm 完成更新",
            "the update was installed through the system installer; restart XenTerm to finish",
        ),
    }
    .to_string())
}

#[cfg(target_os = "linux")]
fn find_install_script(directory: &Path) -> Option<PathBuf> {
    find_install_script_at(directory, 0)
}

#[cfg(target_os = "linux")]
fn find_install_script_at(directory: &Path, depth: u8) -> Option<PathBuf> {
    let candidate = directory.join("install-linux.sh");
    if candidate.is_file() {
        return Some(candidate);
    }
    if depth >= 2 {
        return None;
    }
    let entries = fs::read_dir(directory).ok()?;
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            if let Some(found) = find_install_script_at(&path, depth + 1) {
                return Some(found);
            }
        }
    }
    None
}

#[cfg(target_os = "linux")]
fn install_deb(package: &Path) -> Result<String, String> {
    // `apt-get install ./file.deb` resolves dependencies; `dpkg -i` is the
    // fallback for systems without apt.
    let apt = Command::new("pkexec")
        .arg("apt-get")
        .arg("install")
        .arg("-y")
        .arg(package)
        .output()
        .map_err(|error| {
            format!(
                "{}: {error}",
                t(
                    "无法通过 pkexec 安装 deb 包",
                    "cannot install the deb package through pkexec"
                )
            )
        })?;
    if apt.status.success() {
        return Ok(t(
            "已安装系统包，请重启 XenTerm 完成更新",
            "the system package was installed; restart XenTerm to finish the update",
        )
        .to_string());
    }
    let dpkg = Command::new("pkexec")
        .arg("dpkg")
        .arg("-i")
        .arg(package)
        .output()
        .map_err(|error| {
            format!(
                "{}: {error}",
                t(
                    "无法通过 pkexec 安装 deb 包",
                    "cannot install the deb package through pkexec"
                )
            )
        })?;
    if dpkg.status.success() {
        return Ok(t(
            "已安装系统包，请重启 XenTerm 完成更新",
            "the system package was installed; restart XenTerm to finish the update",
        )
        .to_string());
    }
    Err(format!(
        "{} {} · {}",
        t(
            "安装 deb 包失败，请用系统包管理器手动安装",
            "installing the deb package failed; install it with your package manager"
        ),
        package.display(),
        truncate_detail(&String::from_utf8_lossy(&dpkg.stderr), 300)
    ))
}

#[cfg(target_os = "linux")]
fn install_appimage(appimage: &Path) -> Result<String, String> {
    use std::os::unix::fs::PermissionsExt;
    let mut permissions = fs::metadata(appimage)
        .map_err(|error| {
            format!(
                "{}: {error}",
                t("无法读取 AppImage 文件", "cannot read the AppImage file")
            )
        })?
        .permissions();
    permissions.set_mode(0o755);
    fs::set_permissions(appimage, permissions).map_err(|error| {
        format!(
            "{}: {error}",
            t(
                "无法设置 AppImage 可执行权限",
                "cannot make the AppImage executable"
            )
        )
    })?;
    Command::new(appimage).spawn().map_err(|error| {
        format!(
            "{}: {error}",
            t("无法启动新版 AppImage", "cannot start the new AppImage")
        )
    })?;
    Ok(format!(
        "{} {} · {}",
        t("已启动新版 AppImage：", "the new AppImage has started:"),
        appimage.display(),
        t(
            "请退出当前实例并自行替换旧文件",
            "quit this instance and replace the old file yourself"
        )
    ))
}

#[cfg(any(target_os = "linux", test))]
fn truncate_detail(text: &str, max_chars: usize) -> String {
    let trimmed = text.trim();
    if trimmed.chars().count() <= max_chars {
        return trimmed.to_string();
    }
    let mut short: String = trimmed.chars().take(max_chars).collect();
    short.push('…');
    short
}

// ── Hashing helpers ────────────────────────────────────────────────────────

fn hex_digest(bytes: &[u8]) -> String {
    let mut hex = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        hex.push_str(&format!("{byte:02x}"));
    }
    hex
}

/// Test-only helper: hash an in-memory buffer (the download path hashes a file
/// stream instead).
#[cfg(test)]
fn sha256_bytes(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hex_digest(&hasher.finalize())
}

fn sha256_file(path: &Path) -> Result<String, String> {
    let file = File::open(path).map_err(|error| {
        format!(
            "{}: {error}",
            t("无法读取更新包", "cannot read the update package")
        )
    })?;
    let mut reader = BufReader::new(file);
    let mut hasher = Sha256::new();
    let mut buffer = vec![0u8; DOWNLOAD_BUFFER];
    loop {
        let read = reader.read(&mut buffer).map_err(|error| {
            format!(
                "{}: {error}",
                t("无法读取更新包", "cannot read the update package")
            )
        })?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
    }
    Ok(hex_digest(&hasher.finalize()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn asset(name: &str) -> RemoteAsset {
        RemoteAsset {
            name: name.to_string(),
            url: format!("{ASSET_DOWNLOAD_ROOT}v0.9.0/{name}"),
            size: Some(1024),
            sha256: Some("ab".repeat(32)),
        }
    }

    fn asset_json(name: &str) -> Value {
        json!({
            "name": name,
            "browser_download_url": format!("{ASSET_DOWNLOAD_ROOT}v0.9.0/{name}"),
            "size": 1024,
            "digest": format!("sha256:{}", "ab".repeat(32)),
        })
    }

    fn release(tag: &str, title: &str, prerelease: bool, assets: Vec<Value>) -> Value {
        json!({
            "tag_name": tag,
            "name": title,
            "html_url": format!("https://example.invalid/{tag}"),
            "prerelease": prerelease,
            "draft": false,
            "published_at": "2026-01-02T03:04:05Z",
            "assets": assets,
        })
    }

    fn target(platform: HostPlatform, arch: HostArch) -> UpdateTarget {
        UpdateTarget { platform, arch }
    }

    #[test]
    fn stable_picks_the_latest_stable_tag_and_keeps_its_assets() {
        let list = vec![
            release("beta", "Beta (xt-beta-abcdef0-T1796656735)", true, vec![]),
            release("v0.8.0", "0.8.0", false, vec![asset_json("a.msi")]),
            release("v0.7.9", "0.7.9", false, vec![]),
        ];
        let picked = select_release(&list, Channel::Stable).expect("stable release");
        assert_eq!(picked.version, "xt-v0.8.0");
        assert!(picked.url.ends_with("/v0.8.0"));
        assert_eq!(picked.assets.len(), 1);
        assert_eq!(picked.assets[0].name, "a.msi");
    }

    #[test]
    fn beta_reads_the_embedded_title_version_and_keeps_its_assets() {
        let list = vec![release(
            "beta",
            "Beta (xt-beta-abcdef0-T1796656735)",
            true,
            vec![asset_json("b.tar.gz")],
        )];
        let picked = select_release(&list, Channel::Beta).expect("beta release");
        assert_eq!(picked.version, "xt-beta-abcdef0-T1796656735");
        assert_eq!(picked.assets.len(), 1);
        assert_eq!(
            update_decision(&picked.version, &picked.version),
            Some(UpdateDecision::Current)
        );
        assert_eq!(
            update_decision(&picked.version, "xt-beta-abcdef0-T1796656740"),
            Some(UpdateDecision::Update)
        );
    }

    #[test]
    fn legacy_beta_title_without_the_version_is_ignored() {
        let list = vec![release("beta", "Beta (abcdef0)", true, vec![])];
        assert!(select_release(&list, Channel::Beta).is_none());
    }

    #[test]
    fn a_feed_without_the_channel_is_not_guessed() {
        let list = vec![release("v0.8.0", "0.8.0", false, vec![])];
        assert!(select_release(&list, Channel::Beta).is_none());
        assert!(select_release(&[], Channel::Stable).is_none());
    }

    #[test]
    fn asset_names_follow_the_release_pipeline() {
        assert_eq!(asset_version("xt-v0.8.0").unwrap(), "v0.8.0");
        assert_eq!(
            asset_version("xt-beta-2db155c-T1796802106").unwrap(),
            "beta-2db155c"
        );
        assert!(asset_version("xt-alpha-2db155c-T1796802106").is_none());
        assert!(asset_version("nonsense").is_none());
        assert_eq!(
            target(HostPlatform::Windows, HostArch::X86_64).asset_names("xt-v0.8.0"),
            vec!["xenterm-v0.8.0-windows-x86_64.msi"]
        );
        assert_eq!(
            target(HostPlatform::MacOs, HostArch::Aarch64).asset_names("xt-v0.8.0"),
            vec![
                "xenterm-v0.8.0-macos-aarch64-desktop.zip",
                "xenterm-v0.8.0-macos-aarch64.dmg",
            ]
        );
        assert_eq!(
            target(HostPlatform::Linux, HostArch::X86_64).asset_names("xt-v0.8.0"),
            vec![
                "xenterm-v0.8.0-linux-x86_64-desktop.tar.gz",
                "xenterm-v0.8.0-linux-x86_64.deb",
                "xenterm-v0.8.0-linux-x86_64.AppImage",
            ]
        );
        assert_eq!(
            target(HostPlatform::Linux, HostArch::X86_64)
                .asset_names("xt-beta-2db155c-T1796802106"),
            vec![
                "xenterm-beta-2db155c-linux-x86_64-desktop.tar.gz",
                "xenterm-beta-2db155c-linux-x86_64.deb",
                "xenterm-beta-2db155c-linux-x86_64.AppImage",
            ]
        );
        assert!(target(HostPlatform::Windows, HostArch::Aarch64)
            .asset_names("xt-v0.8.0")
            .is_empty());
        assert!(target(HostPlatform::Other, HostArch::X86_64)
            .asset_names("xt-v0.8.0")
            .is_empty());
    }

    #[test]
    fn each_platform_picks_its_own_published_asset() {
        let version = "xt-v0.9.0";
        let assets = vec![
            asset("xenterm-v0.9.0-windows-x86_64-desktop.zip"),
            asset("xenterm-v0.9.0-windows-x86_64.msi"),
            asset("xenterm-v0.9.0-macos-aarch64-desktop.zip"),
            asset("xenterm-v0.9.0-macos-x86_64-desktop.zip"),
            asset("xenterm-v0.9.0-linux-x86_64-desktop.tar.gz"),
        ];
        let picks = |platform, arch| {
            choose_asset(&assets, version, target(platform, arch)).map(|asset| asset.name.clone())
        };
        assert_eq!(
            picks(HostPlatform::Windows, HostArch::X86_64).as_deref(),
            Some("xenterm-v0.9.0-windows-x86_64.msi")
        );
        assert_eq!(
            picks(HostPlatform::MacOs, HostArch::Aarch64).as_deref(),
            Some("xenterm-v0.9.0-macos-aarch64-desktop.zip")
        );
        assert_eq!(
            picks(HostPlatform::MacOs, HostArch::X86_64).as_deref(),
            Some("xenterm-v0.9.0-macos-x86_64-desktop.zip")
        );
        assert_eq!(
            picks(HostPlatform::Linux, HostArch::X86_64).as_deref(),
            Some("xenterm-v0.9.0-linux-x86_64-desktop.tar.gz")
        );
        // No published artifact for these pairs: do not fall back to another
        // platform's package.
        assert!(picks(HostPlatform::Windows, HostArch::Aarch64).is_none());
        assert!(picks(HostPlatform::Linux, HostArch::Aarch64).is_none());
        assert!(picks(HostPlatform::Other, HostArch::X86_64).is_none());
    }

    #[test]
    fn beta_asset_names_use_the_short_hash() {
        let assets = vec![asset("xenterm-beta-2db155c-linux-x86_64-desktop.tar.gz")];
        let picked = choose_asset(
            &assets,
            "xt-beta-2db155c-T1796802106",
            target(HostPlatform::Linux, HostArch::X86_64),
        )
        .expect("beta asset");
        assert_eq!(
            picked.name,
            "xenterm-beta-2db155c-linux-x86_64-desktop.tar.gz"
        );
    }

    #[test]
    fn an_untrusted_url_is_never_offered() {
        let mut foreign = asset("xenterm-v0.9.0-windows-x86_64.msi");
        foreign.url = "https://evil.invalid/xenterm-v0.9.0-windows-x86_64.msi".to_string();
        assert!(choose_asset(
            &[foreign],
            "xt-v0.9.0",
            target(HostPlatform::Windows, HostArch::X86_64)
        )
        .is_none());
        assert!(trusted_asset_url(
            "https://github.com/ixbaicn/XenTerm/releases/download/v0.9.0/a.msi"
        ));
        assert!(!trusted_asset_url(
            "http://github.com/ixbaicn/XenTerm/releases/download/v0.9.0/a.msi"
        ));
        assert!(!trusted_asset_url(
            "https://github.com/ixbaicn/XenTerm/releases/download/../../etc/passwd"
        ));
        assert!(!trusted_asset_url(
            "https://github.com/ixbaicn/XenTerm/releases/download/v0.9.0/a b.msi"
        ));
    }

    #[test]
    fn a_release_without_a_matching_asset_is_not_offered() {
        let remote = RemoteRelease {
            version: "xt-v0.9.0".to_string(),
            url: "https://github.com/ixbaicn/XenTerm/releases/tag/v0.9.0".to_string(),
            assets: vec![asset("xenterm-v0.9.0-windows-x86_64.msi")],
        };
        let manual = offer(
            &remote,
            UpdateDecision::Update,
            target(HostPlatform::Linux, HostArch::X86_64),
        );
        assert!(!manual.available);
        assert!(manual.asset.is_none());
        assert_eq!(manual.message, no_installable_asset_message());

        let automatic = offer(
            &remote,
            UpdateDecision::Update,
            target(HostPlatform::Windows, HostArch::X86_64),
        );
        assert!(automatic.available);
        assert_eq!(
            automatic.asset.map(|asset| asset.name).as_deref(),
            Some("xenterm-v0.9.0-windows-x86_64.msi")
        );
    }

    #[test]
    fn a_current_build_is_never_offered_for_download() {
        let remote = RemoteRelease {
            version: "xt-v0.9.0".to_string(),
            url: "https://github.com/ixbaicn/XenTerm/releases/tag/v0.9.0".to_string(),
            assets: vec![asset("xenterm-v0.9.0-windows-x86_64.msi")],
        };
        let offer = offer(
            &remote,
            UpdateDecision::Current,
            target(HostPlatform::Windows, HostArch::X86_64),
        );
        assert!(!offer.available);
        assert!(offer.asset.is_none());
    }

    #[test]
    fn digests_are_parsed_strictly() {
        let digest = format!("sha256:{}", "AB".repeat(32));
        assert_eq!(
            parse_sha256_digest(&digest),
            Some("ab".repeat(32)),
            "uppercase hex is normalised"
        );
        assert_eq!(parse_sha256_digest("sha512:abcd"), None);
        assert_eq!(
            parse_sha256_digest(&format!("sha256:{}", "ab".repeat(31))),
            None
        );
        assert_eq!(
            parse_sha256_digest(&format!("sha256:{}", "zz".repeat(32))),
            None
        );
        assert_eq!(parse_sha256_digest(""), None);
        assert_eq!(
            RemoteAsset::from_json(&json!({
                "name": "a.msi",
                "browser_download_url": "https://example.invalid/a.msi",
                "size": 10,
            }))
            .unwrap()
            .sha256,
            None,
            "a missing digest is not an error"
        );
    }

    #[test]
    fn sha256_matches_known_vectors() {
        assert_eq!(
            sha256_bytes(b""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            sha256_bytes(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn asset_names_are_safe_file_names() {
        assert!(safe_asset_name("xenterm-v0.9.0-windows-x86_64.msi"));
        assert!(safe_asset_name(
            "xenterm-beta-2db155c-linux-x86_64-desktop.tar.gz"
        ));
        assert!(!safe_asset_name(""));
        assert!(!safe_asset_name("../etc/passwd"));
        assert!(!safe_asset_name("a/b.msi"));
        assert!(!safe_asset_name("a\\b.msi"));
        assert!(!safe_asset_name("a b.msi"));
        assert!(!safe_asset_name("a\u{7}.msi"));
    }

    #[test]
    fn status_json_covers_every_state() {
        let idle: Value =
            serde_json::from_str(&status_json(DownloadState::Idle, 0, 0, None, None)).unwrap();
        assert_eq!(idle["state"], "idle");
        assert_eq!(idle["received"], 0);
        assert_eq!(idle["total"], 0);
        assert!(idle["path"].is_null());
        assert!(idle["error"].is_null());

        let downloading: Value = serde_json::from_str(&status_json(
            DownloadState::Downloading,
            512,
            1024,
            None,
            None,
        ))
        .unwrap();
        assert_eq!(downloading["state"], "downloading");
        assert_eq!(downloading["received"], 512);
        assert_eq!(downloading["total"], 1024);

        let ready: Value = serde_json::from_str(&status_json(
            DownloadState::Ready,
            1024,
            1024,
            Some("/tmp/xenterm-update/a.msi"),
            None,
        ))
        .unwrap();
        assert_eq!(ready["state"], "ready");
        assert_eq!(ready["received"], 1024);
        assert_eq!(ready["path"], "/tmp/xenterm-update/a.msi");

        let failed: Value = serde_json::from_str(&status_json(
            DownloadState::Failed,
            10,
            1024,
            None,
            Some("network down"),
        ))
        .unwrap();
        assert_eq!(failed["state"], "failed");
        assert_eq!(failed["error"], "network down");
        assert!(failed["path"].is_null());
    }

    #[test]
    fn macos_bundle_is_found_from_the_executable() {
        assert_eq!(
            app_bundle_from_exe(Path::new(
                "/Applications/XenTerm.app/Contents/MacOS/xenterm_app"
            )),
            Some(PathBuf::from("/Applications/XenTerm.app"))
        );
        assert_eq!(
            app_bundle_from_exe(Path::new("/usr/local/bin/xenterm")),
            None
        );
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn linux_install_mode_never_prompts_for_a_home_install() {
        let home = Path::new("/home/alice");
        assert_eq!(
            linux_install_mode_for(
                Path::new("/home/alice/.local/lib/xenterm/app/xenterm"),
                Some(home)
            ),
            LinuxInstallMode::User
        );
        assert_eq!(
            linux_install_mode_for(Path::new("/usr/local/lib/xenterm/app/xenterm"), Some(home)),
            LinuxInstallMode::System(Some(PathBuf::from("/usr/local")))
        );
        assert_eq!(
            linux_install_mode_for(Path::new("/usr/bin/xenterm"), Some(home)),
            LinuxInstallMode::System(None)
        );
        assert_eq!(
            linux_install_mode_for(Path::new("/tmp/xenterm/xenterm"), Some(home)),
            LinuxInstallMode::User
        );
    }

    #[test]
    fn long_installer_errors_are_truncated() {
        assert_eq!(truncate_detail("  short  ", 100), "short");
        let long = "x".repeat(400);
        let truncated = truncate_detail(&long, 10);
        assert_eq!(
            truncated.chars().count(),
            11,
            "ten characters plus ellipsis"
        );
        assert!(truncated.ends_with('…'));
    }
}
