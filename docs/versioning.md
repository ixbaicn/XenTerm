# 版本号规范 / Versioning

**简体中文** | [English](#english)

本文是版本号规范 v1 在本仓库的落地说明。规范正文以本文为准。

## 格式（§1）

- 稳定版：`xt-v<M>.<m>.<p>`（如 `xt-v0.7.3`）
- 预发布版：`xt-<channel>-<hash7>-T<unix_seconds>`（如 `xt-beta-1a2b3c4-T1760000000`）
- channel 白名单：`beta | alpha | dev`；`hash7` 是 7 位小写十六进制的提交哈希；`T` 后是 10 位 UTC 秒级时间戳
- 合法正则：`^xt-(v[0-9]+\.[0-9]+\.[0-9]+|(beta|alpha|dev)-[0-9a-f]{7}-T[0-9]{10})$`

## 权威来源（§2）

优先级：`XT_VERSION` 环境变量 > git tag > 分支推导 > dev 兜底。

- `XT_VERSION` 非空时必须通过 §1 校验，否则构建失败，**不静默回退**
- 稳定 tag 与 `XT_VERSION` 不一致时以 `XT_VERSION` 为准并记录警告
- 分支推导：`release/*` → 稳定版（取 Cargo.toml 的版本号，正式以 tag 为准）；`beta*` → beta；`alpha*` → alpha；其余 → dev

## 禁止事项（§3）与注入方式（§5）

- 源码中不硬编码版本号；禁止在运行期通过 git/网络取版本号
- 版本号的**唯一合法拼接点是 [scripts/version.sh](../scripts/version.sh)**；Rust 侧由 [build.rs](../crates/xenterm/build.rs) 调用它，以编译期环境变量 `XT_VERSION` 注入，运行期通过 `crates/xenterm/src/version.rs` 的 `version::VERSION` 只读
- `crates/xenterm/Cargo.toml` 的 `[package] version` 仅作为打包元数据（MSI / Info.plist / AUR 需要 semver），不是应用的显示版本

## version.sh 契约（§4）与可追溯（§6）

- stdout 仅一行版本号，日志走 stderr；退出码 0 成功、非 0 失败
- 每次构建在仓库根生成 `version.json`（不提交，随发布产物分发），字段固定：

| 字段 | 含义 |
| --- | --- |
| `version` | 完整版本字符串 |
| `channel` | `stable` / `beta` / `alpha` / `dev` |
| `semver` | 稳定版的三段号，预发布为 `null` |
| `hash` | 预发布的 hash7，稳定版为 `null` |
| `timestamp` | 预发布的 Unix 秒，稳定版为 `null` |
| `source` | `xt-version` / `git-tag` / `branch` / `dev-fallback` |
| `branch` / `tag` | 参与推导的分支 / tag，未参与为 `null` |
| `generated_at` | 生成时刻（UTC，ISO 8601） |

## 校验（§7）

- 生成时自检：version.sh 组装出的版本号不合规立即非 0 退出，任何失败都不降级为 dev
- 单一来源自检：version.sh 校验 `apps/xenterm/pubspec.yaml` 的 `version` 前缀与
  `crates/xenterm/Cargo.toml` 的 crate 版本一致，不一致直接失败（避免本地
  `flutter build` 打上与产品版本不一致的包）
- 构建注入自检：`XT_VERSION` 非法时 build.rs 直接令构建失败
- CI 二次校验：[release.yml](../.github/workflows/release.yml) 的 `prepare` 作业用 `scripts/version.sh` 解析版本并再次校验 §1 格式，同时要求 `vX.Y.Z` 标签与 `crates/xenterm/Cargo.toml`、`Cargo.lock` 中的版本完全一致；`scripts/release.ps1` 在打标签前还会验证 `xenterm --version` 输出 `xenterm xt-vX.Y.Z`

## 更新检测（§8）

判定逻辑在 `crates/xenterm/src/version.rs::update_decision`，已覆盖单元测试：

- 稳定版：按 semver 大小比较；远端更旧视为异常（不更新、记录）
- beta：完整版本字符串（`<hash7>-T<timestamp>`）才是构建身份；完全相同 → 当前版本；远端时间戳更新（无论 hash 是否相同，例如同一 commit 被 CI 重新构建）→ 有更新；远端时间戳更旧 → 不更新并记录异常
- alpha / dev：不提供更新检测，客户端应禁用自动更新
- 跨 channel（稳定 vs beta）不比较
- 桌面端实现：`crates/xenterm/src/update.rs` 从 GitHub Releases 取当前通道的最新发布
  （稳定版取 `vX.Y.Z` tag；滚动 beta 取标题 `Beta (<完整版本串>)` 的 `beta` release（标题中的版本串与产物内嵌版本一致，不用发布时间推导）），构造
  远端版本串后交给 `update_decision` 判定；设置 → 关于 可立即检查，自动检查可在设置中
  关闭，启动时仅在发现新版本时于顶部提示并提供链接

### 更新产物选择与校验（§8 补充）

发现新版本后，`update.rs` 再按运行平台与架构从该 release 的 assets 中选**唯一**一个可安装产物：

| 平台 / 架构 | 产物名（`<version>`） | 安装方式 |
| --- | --- | --- |
| Windows x86_64 | `xenterm-<version>-windows-x86_64.msi` | `msiexec /i <文件> /passive /norestart`，随后应用退出以便替换文件 |
| macOS aarch64 / x86_64 | `xenterm-<version>-macos-<arch>-desktop.zip`（兼容 `.dmg`） | 解压后用 ditto 替换 `/Applications/XenTerm.app`（先备份、失败回滚）；不在 `/Applications` 或不可写时在访达中显示解压结果供手动拖入；`.dmg` 直接 `open` |
| Linux x86_64（aarch64 同理） | `xenterm-<version>-linux-x86_64-desktop.tar.gz`（兼容 `.deb` / `.AppImage`） | 解压后运行包内 `install-linux.sh`；用户目录安装直接执行，系统安装经 `pkexec` 提权；`.deb` 走 `apt-get`/`dpkg`，AppImage 赋予可执行权限后启动 |

- `<version>`：稳定版为 `vX.Y.Z`，beta 为 `beta-<hash7>`（即 `xt-beta-<hash7>-T<时间戳>` 去掉 `xt-` 前缀与 `-T…` 后缀后的产物名）
- 找不到匹配产物（例如尚未发布的架构）时返回 `available=false`，消息说明“无可用安装包，请手动下载”，不抛错
- 下载 URL 只来自本次检查结果并由核心保存，FFI 不接受调用方传入的 URL；下载前清空临时目录，校验 HTTP 200、长度与 `size` 一致、`digest`（`sha256:<hex>`）存在时校验 SHA-256，任何失败都会删除文件并给出具体错误
- 安装前重新计算 SHA-256；只执行核心从官方 release 下载并校验过的产物，Windows 安装参数固定
- 移动端预览产物（`xenterm-<version>-android-<abi>.apk`、`xenterm-<version>-ios-arm64-unsigned.ipa`）与桌面更新无关：移动端隐藏一键更新，由应用商店或手动安装更新；桌面更新选择只匹配上表列出的桌面包名

<a name="english"></a>

## English

This document describes how versioning spec v1 is implemented in this
repository.

- **Format (§1)** — stable `xt-v<M>.<m>.<p>` (e.g. `xt-v0.7.3`); prerelease
  `xt-<channel>-<hash7>-T<unix_seconds>` with channel ∈ `beta|alpha|dev`.
  Legal regex:
  `^xt-(v[0-9]+\.[0-9]+\.[0-9]+|(beta|alpha|dev)-[0-9a-f]{7}-T[0-9]{10})$`
- **Authority (§2)** — `XT_VERSION` env > git tag > branch derivation
  (`release/*` → stable from Cargo.toml, `beta*` → beta, `alpha*` → alpha,
  anything else → dev) > dev fallback. A non-empty `XT_VERSION` that fails the
  §1 check fails the build; it is never silently downgraded.
- **Single assembly point (§3/§4/§5)** — [scripts/version.sh](../scripts/version.sh)
  is the only place a version string may be assembled. [build.rs](../crates/xenterm/build.rs)
  calls it and injects the result as the compile-time `XT_VERSION`; runtime
  code reads `crates/xenterm/src/version.rs::VERSION`. The crate's
  `[package] version` remains packaging metadata (MSI / Info.plist / AUR need
  plain semver).
- **Traceability (§6)** — every build writes `version.json` (schema above) at
  the repository root; it is gitignored and shipped inside release artifacts.
- **Checks (§7)** — version.sh self-checks its output and verifies that the
  `version` prefix in `apps/xenterm/pubspec.yaml` matches the crate version
  (a drifted Flutter package version fails the build); build.rs fails the
  build on any script failure; the release workflow's `prepare` job re-checks
  the `§1` format and requires a `vX.Y.Z` tag to match both
  `crates/xenterm/Cargo.toml` and `Cargo.lock`. `scripts/release.ps1` verifies
  `xenterm --version` prints `xenterm xt-vX.Y.Z` before tagging.
- **Update detection (§8)** — `crates/xenterm/src/version.rs::update_decision`: stable
  compares semver; beta compares the full version string: only an identical
  hash and timestamp is current, a remote artifact with a newer timestamp is an
  update even when the hash is the same (the same commit rebuilt by CI), and an
  older remote timestamp is a downgrade anomaly. alpha/dev and cross-channel
  pairs never auto-update.
- **Update check (§8)** — `crates/xenterm/src/update.rs` reads GitHub Releases for
  the running channel (a stable `vX.Y.Z` tag, or the rolling `beta` release's
  `Beta (<full xt-beta version>)` title (the title carries the exact embedded version)), builds the remote version string and hands it to
  `update_decision`. Settings → About can check on demand; automatic checks can
  be disabled and, at startup, only a newer build produces the top banner.
- **Update assets and verification (§8, one-click update)** — after a decision of
  "update", `update.rs` picks exactly one installable asset for the running
  platform/architecture: `xenterm-<version>-windows-x86_64.msi` on Windows
  x86_64 (path: `msiexec /i <file> /passive /norestart`, then the app exits so
  the installer can replace its files); `xenterm-<version>-macos-<arch>-desktop.zip`
  on macOS arm64/x86_64 (a `.dmg` is accepted as well; the zip is extracted and
  `/Applications/XenTerm.app` is replaced with a backup/rollback, or Finder is
  opened for a manual drag when the app is elsewhere or the folder is not
  writable); `xenterm-<version>-linux-x86_64-desktop.tar.gz` on Linux x86_64
  (`.deb`/`.AppImage` accepted too; the bundle's `install-linux.sh` runs after
  extraction — directly for a per-user install, through `pkexec` for a system
  install; a `.deb` goes through `apt-get`/`dpkg`; an AppImage is made
  executable and started). `<version>` is `vX.Y.Z` for stable and
  `beta-<hash7>` for the rolling beta (the `xt-beta-<hash7>-T<timestamp>`
  version minus the `xt-` prefix and `-T…` suffix).
- A release without a matching asset reports `available=false` and "no
  installable package, download it manually" — it is not an error. The download
  URL is chosen and stored by the core on that check; the FFI never accepts a
  caller-supplied URL. Downloads start from an empty temporary directory and
  must return HTTP 200 with a length equal to the API `size`, and their SHA-256
  must match the reported `digest` (`sha256:<hex>`) when present; any failure
  deletes the file and reports the concrete error. The hash is re-verified
  before installing, and the Windows installer arguments are fixed.
- The mobile preview assets (`xenterm-<version>-android-<abi>.apk`,
  `xenterm-<version>-ios-arm64-unsigned.ipa`) are unrelated to desktop
  self-updates: mobile hides one-click updates and is updated through the app
  store or a manual install, while the desktop selector only matches the
  desktop names above.
