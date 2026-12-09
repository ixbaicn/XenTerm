//! Update check against the project's GitHub Releases.
//!
//! The version *decision* lives in [`crate::version`]; this module only turns
//! the release feed into a remote version string the spec understands, so a
//! stable build compares semver and a beta build compares its hash/timestamp.
//! Network access is deliberately isolated here: the bridge runs it in a
//! background isolate, and a failure is a message, never a startup blocker.

use anyhow::{Context, Result};
use serde_json::Value;
use std::time::Duration;

use crate::i18n::t;
use crate::version::{update_decision, Channel, UpdateDecision, VersionInfo, VERSION};

const RELEASES_URL: &str = "https://api.github.com/repos/ixbaicn/XenTerm/releases?per_page=30";
const USER_AGENT: &str = concat!("XenTerm/", env!("XT_VERSION"));

/// The outcome of one check, in the shape the UI shows.
#[derive(Debug, Clone)]
pub struct UpdateReport {
    pub current: String,
    pub latest: String,
    pub available: bool,
    pub url: Option<String>,
    pub message: String,
}

/// A version offered by the feed, before the spec comparison.
struct RemoteRelease {
    version: String,
    url: String,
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
/// `beta` with a `Beta (<full xt-beta version>)` title. A fork or a build without a release
/// feed simply reports "no update information" rather than guessing.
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
            })
        }),
        Channel::Alpha | Channel::Dev => None,
    }
}

/// Runs one update check. The error string is already user-facing.
pub fn check_for_update() -> Result<UpdateReport, String> {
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
    let (available, message) = match decision {
        UpdateDecision::Update => (
            true,
            t("发现新版本", "a newer version is available").to_string(),
        ),
        UpdateDecision::Current => (
            false,
            t("当前已是最新版本", "you are running the latest version").to_string(),
        ),
        UpdateDecision::Skew => (
            false,
            t(
                "远端版本比当前构建旧，已忽略",
                "the remote build is older than this one; ignored",
            )
            .to_string(),
        ),
        UpdateDecision::Disabled => (
            false,
            t(
                "该构建不参与更新比较",
                "this build does not take part in update comparison",
            )
            .to_string(),
        ),
    };
    Ok(UpdateReport {
        current: VERSION.to_string(),
        latest: remote.version,
        available,
        url: Some(remote.url),
        message,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn release(tag: &str, title: &str, prerelease: bool) -> Value {
        json!({
            "tag_name": tag,
            "name": title,
            "html_url": format!("https://example.invalid/{tag}"),
            "prerelease": prerelease,
            "draft": false,
            "published_at": "2026-01-02T03:04:05Z",
        })
    }

    #[test]
    fn stable_picks_the_latest_stable_tag() {
        let list = vec![
            release("beta", "Beta (abcdef0)", true),
            release("v0.8.0", "0.8.0", false),
            release("v0.7.9", "0.7.9", false),
        ];
        let picked = select_release(&list, Channel::Stable).expect("stable release");
        assert_eq!(picked.version, "xt-v0.8.0");
        assert!(picked.url.ends_with("/v0.8.0"));
    }

    #[test]
    fn beta_reads_the_embedded_title_version() {
        let list = vec![release("beta", "Beta (xt-beta-abcdef0-T1796656735)", true)];
        let picked = select_release(&list, Channel::Beta).expect("beta release");
        // The publish time in the fixture is 2026-01-02; the title timestamp
        // must win because that is what the installed artifact contains.
        assert_eq!(picked.version, "xt-beta-abcdef0-T1796656735");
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
        let list = vec![release("beta", "Beta (abcdef0)", true)];
        assert!(select_release(&list, Channel::Beta).is_none());
    }

    #[test]
    fn a_feed_without_the_channel_is_not_guessed() {
        let list = vec![release("v0.8.0", "0.8.0", false)];
        assert!(select_release(&list, Channel::Beta).is_none());
        assert!(select_release(&[], Channel::Stable).is_none());
    }
}
