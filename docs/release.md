# 发版 / Release

**简体中文** | [English](#english)

使用发布脚本，让 Git tag 指向的提交本身就已经包含匹配的版本号。

```powershell
.\scripts\release.ps1 v0.8.0 -Push
```

脚本会：

- 要求已跟踪文件没有未提交改动
- 更新 `crates/xenterm/Cargo.toml`、`Cargo.lock` 里的 `xenterm` 版本号，以及
  `apps/xenterm/pubspec.yaml` 的 `version` 前缀（Flutter 打包元数据）
- 运行 `cargo check --locked`
- 以 `XT_VERSION=xt-vX.Y.Z` 运行构建，验证 `xenterm --version` 输出 `xenterm xt-vX.Y.Z`
- 提交版本号变更
- 创建 annotated tag
- 传入 `-Push` 时推送当前分支和 tag

应用的完整版本号遵循 [版本号规范](versioning.md)：稳定版是 `xt-vX.Y.Z`，
由 `scripts/version.sh` 唯一拼接。`crates/xenterm/Cargo.toml` 里的 semver 只作打包元数据
（Windows MSI、macOS Info.plist 与 AUR 包元数据需要使用 semver）。

如果想先在本地创建提交和 tag，不立即推送：

```powershell
.\scripts\release.ps1 v0.8.0
git push origin HEAD
git push origin v0.8.0
```

Release workflow 也会检查推送上来的 tag。比如 tag 名是 `v0.8.0` 时，
`crates/xenterm/Cargo.toml` 和 `Cargo.lock` 必须是 `0.8.0`，否则 workflow 会在构建前失败。

## 发布产物

`v*` 标签构建并发布桌面应用与移动端预览：Flutter UI 与完整 Rust 核心
（`xenterm_bridge`）打包在同一个压缩包里，解压即用；Android 与 iOS 产物随同一次
Release 一起发布。

| 平台 | 产物 |
| --- | --- |
| Windows x86_64 | `xenterm-<版本>-windows-x86_64-desktop.zip` 与 `xenterm-<版本>-windows-x86_64.msi` |
| macOS aarch64 / x86_64 | `xenterm-<版本>-macos-<arch>-desktop.zip`（含 `XenTerm.app`） |
| Linux x86_64 | `xenterm-<版本>-linux-x86_64-desktop.tar.gz` |
| Android arm64-v8a / armeabi-v7a / x86_64 | `xenterm-<版本>-android-<abi>.apk`（release 构建，模板 debug 签名，可直接安装） |
| iOS arm64 | `xenterm-<版本>-ios-arm64-unsigned.ipa`（未签名真机包，需自行签名后安装） |

移动端产物由 `release.yml` 的 `Android APK` 与 `iOS IPA (unsigned)` 作业构建，校验
桥接运行时后与桌面包一起挂到同一个 GitHub Release（稳定 tag 与滚动 `beta`）。签名与
商店发布仍为手动流程，详见 [docs/mobile.md](mobile.md)。

- Android 预览包使用 Flutter 模板的 debug 签名（runner 自动生成的 keystore）。同一
  构建内三个 ABI 共用同一签名，但不同 CI 构建的 debug keystore 不保证相同，因此预览包
  之间可能无法原位升级；安装新预览包前通常需要先卸载旧版，应用本地数据会随之丢失。
  需要可原位升级的通道时，应改为私有 release keystore 签名（未包含在本仓库的公开
  构建里）。
- iOS 预览包未签名：没有 Apple Developer 账号时由用户自行签名（Sideloadly、AltStore、
  Xcode 等）后安装；重新下载同一 IPA 不会补上签名。

Windows 的 MSI 由 `packaging/windows/main.wxs` 定义、
`apps/xenterm/tool/package_windows_installer.ps1` 生成（使用固定版本的 WiX Toolset 3.14.1，
由 `scripts/install-wix.ps1` 安装）：按机器安装到系统声明的 `Program Files`，不写死盘符或
绝对路径；安装目录、可选功能与静默参数见下文〈Windows 安装器〉。便携 zip 则保持配置写在
程序旁边。

CLI / MCP 服务核心不单独打包：它就在桌面包的 `xenterm_bridge` 动态库里，自动化场景
从源码构建。Flutter 未发布 Linux arm64 SDK，因此桌面包暂不含 aarch64。

桌面包由 `apps/xenterm/tool/bundle_native.sh`（把 bridge 放到 Flutter 产物旁）和
`apps/xenterm/tool/package_desktop.sh`（打包并重签 macOS bundle）生成。

### Windows 安装器

MSI 是标准的按机器安装包，更新方式就是安装新版本的 MSI（major upgrade），安装器本身不
检查或下载更新。`ProgramFiles64Folder`、`ProgramMenuFolder`、`DesktopFolder` 都取自
Windows Installer 声明的系统目录，`INSTALLFOLDER` 决定实际安装目录（默认
`<系统 Program Files>\XenTerm`）。

可选功能（WixUI_FeatureTree，首次安装默认全选）：

- **XenTerm**（必需）——主程序。在 Customize 页选中它后点 *Browse* 可以修改安装目录。
- **开始菜单快捷方式**、**桌面快捷方式**——所有用户可见，卸载时随产品删除。
- **加入系统 PATH**——把安装目录追加到机器 PATH，便于在终端里直接运行 `xenterm.exe`。

静默安装与功能选择：

```powershell
# 默认安装（三项可选集成全部启用）
msiexec /i xenterm-<版本>-windows-x86_64.msi /qn

# 自定义安装目录（INSTALLFOLDER 优先于注册表里记住的旧目录）
msiexec /i xenterm-<版本>-windows-x86_64.msi /qn INSTALLFOLDER="D:\Apps\XenTerm"

# 不要 PATH 与桌面快捷方式（ADDLOCAL=ALL 后再用 REMOVE 取消指定功能）
msiexec /i xenterm-<版本>-windows-x86_64.msi /qn ADDLOCAL=ALL REMOVE=CommandLineIntegration,DesktopIntegration

# 修复（重装缺失文件与快捷方式，不会重新启用用户取消过的功能）
msiexec /fomus "{ProductCode}"

# 静默卸载（删除程序文件与安装器自己的集成，保留 %APPDATA% 用户数据）
msiexec /x "{ProductCode}" /qn
```

- **升级**：固定 UpgradeCode + major upgrade，安装新版本 MSI 会原地替换旧版，并通过
  MigrateFeatures 保留用户的功能选择；自定义安装目录从注册表恢复，命令行 `INSTALLFOLDER`
  优先。升级、Change 与修复时会提示关闭正在运行的 XenTerm 或占用 exe 的 MCP 客户端。
  从 feature tree 之前的旧 MSI（如 0.7.3）升级时，旧包没有可迁移的可选功能状态，
  因此三项可选集成会按默认值全部安装（包括把安装目录加入系统 PATH）。
- **应用和功能**：提供 Change（重新选择可选功能）、Repair 与 Uninstall；帮助/更新信息链接
  指向 GitHub Releases（安装器本身不检查、不下载更新，客户端启动时的版本检查见
  [版本号规范](versioning.md) §8）。
- **注册表契约**（64 位视图）：`HKLM\SOFTWARE\XenTerm` 下 `InstallLocation` 记录安装目录，
  `Version` 记录完整应用版本（发布流水线写 `scripts/version.sh` 的结果，如 `xt-v0.8.0`；
  本地构建未设置 `XT_VERSION` 时回退为 `-Version` 的值），`CommandLinePath=1`（DWORD）标记 PATH 条目
  归安装器所有。卸载会删除这些值；从没有记录该键的旧 MSI（如 0.7.3）升级时，安装器会回退
  读取旧产品在应用和功能中的 `InstallLocation`（0.7.3 及之后的 MSI 已经写入该值），因此
  自定义安装目录同样能保留。
- **PATH 归属**：安装器只追加、也只删除自己写入的 PATH 条目。若安装前安装目录已经在系统
  PATH 中，它不会接管该条目，卸载时也不会删除——因为那不是它加的。Windows Installer 的
  Environment 表按值删除，如果用户在安装后手工加入了完全相同的目录，卸载可能删掉其中一条；
  无关条目不会被删除。PATH 改动对新开的终端生效。
- **用户数据**：卸载只清理程序文件、快捷方式、上述注册表值与自己的 PATH 条目，不会删除
  `%APPDATA%\xenterm\XenTerm` 下的配置、会话与日志数据。
- **构建**：除 WiX 3.14.1 外还需要 `cl.exe`（MSVC C 工具链；Flutter Windows 桌面构建本身
  已要求 VS C++ 工具链）。两个立即自定义动作由构建脚本就地编译，并静态链接 CRT，因此 MSI
  不依赖额外运行库，构建过程也不下载任何东西。维护者细节见
  [packaging/windows/README.md](../packaging/windows/README.md)。
- **已知限制**：产物尚未代码签名，SmartScreen 可能提示未知发布者；同一 ProductVersion 的
  beta 重建包（新产品码）会通过 AllowSameVersionUpgrades 覆盖已安装的同版本包，这与
  [版本号规范](versioning.md) §8 的 beta 同版本语义一致——不要依赖 MSI 区分同一版本号的
  不同 beta 构建。

### Linux 安装器

Linux 的 tar.gz 解压后即可运行，同时也附带 `install-linux.sh`（源码在
`assets/install-linux.sh`）。它把整个 Flutter bundle 安装到固定布局，并可选做
用户级集成：

```bash
tar -xzf xenterm-*-linux-x86_64-desktop.tar.gz
cd xenterm-*-linux-x86_64-desktop

./install-linux.sh --user                      # 默认安装到 ~/.local
./install-linux.sh --user --prefix ~/opt/xenterm
./install-linux.sh --user --uninstall          # 只删除未被修改的安装文件
sudo ./install-linux.sh --prefix /opt/xenterm  # 系统级安装（禁止 PATH/桌面集成）
```

- 默认布局：`<prefix>/lib/xenterm/app/` 放完整 bundle，`<prefix>/bin/xenterm`
  是启动 wrapper（保留 bundle 目录结构），图标与 `.desktop` 放在 `<prefix>/share`；
  开始菜单项默认启用。
- `--user` 默认把 `<prefix>/bin` 写入 shell PATH：在 `~/.profile`/`~/.bash_profile`
  /`~/.bashrc`/`${ZDOTDIR:-$HOME}/.zshrc` 中维护带标记的托管块（幂等、不改无关内容、
  拒绝 symlink rc 文件），并把快捷方式复制到 `xdg-user-dir DESKTOP`；没有该命令时
  跳过并提示。`--prefix` 含 `:` 时需显式 `--no-add-to-path`。
- 安装选项持久化在 `<prefix>/share/xenterm/installer/options`：重复安装沿用旧选择，
  显式 `--add-to-path`/`--desktop-shortcut`/`--start-menu`（或 `--no-*`）覆盖；
  安装目录与 XDG 桌面目录包含空格/非 ASCII 字符也支持。
- `--uninstall` 先整体校验 SHA-256 manifest 再删除：被修改、被替换成 symlink 或
  清单路径异常的条目会保留并让卸载非 0 退出，因此不会出现半卸载；清单之外的文件
  一律不动。prefix 下没有本安装器状态时，卸载是安全的空操作。
- 安全边界：系统安装（无 `--user`）从不猜测已登录桌面用户，PATH 与 XDG 桌面快捷
  方式必须搭配 `--user`；`--user` 从不调用 sudo。脚本只管理自己的固定布局，不碰
  发行版包、`~/.ssh`、用户配置数据，卸载也不会删除用户 profile。
- 该安装器不覆盖已存在的同名外来 wrapper/图标/launcher；遇到时直接报错并保持原文件。
- 自定义系统 prefix（例如 `/opt/xenterm`）默认不在 `XDG_DATA_DIRS` 中，部分桌面环境
  可能不显示开始菜单项；使用 `--user` 的默认 prefix 或把该 prefix 的 `share` 加入
  `XDG_DATA_DIRS` 即可。

推送 `main` 分支会以滚动 beta 的形式发布预览版；`workflow_dispatch` 可选择
beta、stable（对指定 tag 重试发布）或 dry-run（只构建产物）。

<a name="english"></a>

## English

Use the release helper so the tag points at a commit whose crate version
matches the tag.

```powershell
.\scripts\release.ps1 v0.8.0 -Push
```

The script:

- requires no uncommitted tracked-file changes
- updates the version in `crates/xenterm/Cargo.toml`, the `xenterm` entry in
  `Cargo.lock`, and the `version` prefix in `apps/xenterm/pubspec.yaml` (Flutter
  packaging metadata)
- runs `cargo check --locked`
- builds with `XT_VERSION=xt-vX.Y.Z` and verifies `xenterm --version` prints
  `xenterm xt-vX.Y.Z`
- commits the version bump
- creates an annotated tag
- pushes the current branch and tag when `-Push` is passed

The application version string follows the [versioning spec](versioning.md):
stable builds report `xt-vX.Y.Z`, assembled only by `scripts/version.sh`. The
semver in `crates/xenterm/Cargo.toml` remains packaging metadata (the Windows
MSI, the macOS Info.plist and AUR package metadata).

To prepare the commit and tag without pushing:

```powershell
.\scripts\release.ps1 v0.8.0
git push origin HEAD
git push origin v0.8.0
```

The release workflow also checks pushed tags. A tag named `v0.8.0` must match
`crates/xenterm/Cargo.toml` and `Cargo.lock` at `0.8.0`, otherwise the workflow
fails before building.

### Artifacts

A `v*` tag builds and publishes the desktop application and the mobile preview:
the Flutter UI and the whole Rust core (the `xenterm_bridge` library) inside one
archive per platform, with the Android and iOS artifacts attached to the same
release.

| Platform | Artifact |
| --- | --- |
| Windows x86_64 | `xenterm-<version>-windows-x86_64-desktop.zip` and `xenterm-<version>-windows-x86_64.msi` |
| macOS aarch64 / x86_64 | `xenterm-<version>-macos-<arch>-desktop.zip` with `XenTerm.app` |
| Linux x86_64 | `xenterm-<version>-linux-x86_64-desktop.tar.gz` |
| Android arm64-v8a / armeabi-v7a / x86_64 | `xenterm-<version>-android-<abi>.apk` (release build, template debug keystore; installs directly) |
| iOS arm64 | `xenterm-<version>-ios-arm64-unsigned.ipa` (unsigned device build; sign it with your own team before installing) |

The mobile artifacts are built by the `Android APK` and `iOS IPA (unsigned)` jobs
in `release.yml`, verified for the bridge runtime, and attached to the same
GitHub Release as the desktop archives (stable tags and the rolling `beta`).
Signing and store publishing stay manual; see [docs/mobile.md](mobile.md).

- Android preview APKs use the Flutter template's debug signing (a keystore
  generated on the runner). The three ABIs of one build share a signature, but
  different CI builds are not guaranteed to use the same debug keystore, so a
  newer preview may not install over an older one; uninstalling the old build
  first can be required and drops local app data. An in-place-upgradable
  channel needs a private release keystore (not part of this public build).
- The iOS preview IPA is unsigned: without an Apple Developer account the user
  signs it (Sideloadly, AltStore, Xcode, ...) before installing; re-downloading
  the same IPA does not add a signature.

The Windows MSI is defined by `packaging/windows/main.wxs` and built by
`apps/xenterm/tool/package_windows_installer.ps1` with the pinned WiX Toolset
3.14.1 installed by `scripts/install-wix.ps1`: a per-machine install into the
system-declared `Program Files`, with no hardcoded drive or absolute path. The
install directory, optional features and silent switches are described in the
[Windows installer](#windows-installer) section below. The portable zip keeps
its profile beside the executable.

The CLI/MCP service core is not packaged separately: it ships inside the desktop
archive's bridge library, and automation users build it from source. Flutter
publishes no Linux arm64 SDK, so there is no aarch64 desktop archive.

`apps/xenterm/tool/bundle_native.sh` stages the bridge next to the Flutter
output, and `apps/xenterm/tool/package_desktop.sh` archives it and re-signs the
macOS bundle.

### Windows installer

The MSI is a standard per-machine package. Updating means installing a newer MSI
(a major upgrade); the installer never checks for or downloads updates.
`ProgramFiles64Folder`, `ProgramMenuFolder` and `DesktopFolder` all come from
the Windows Installer system folders, and `INSTALLFOLDER` decides the actual
directory (default `<system Program Files>\XenTerm`).

Optional features (WixUI_FeatureTree; all selected by default on a first
install):

- **XenTerm** (required) — the application. Select it on the Customize page and
  click *Browse* to change the install directory.
- **Start menu shortcut** and **desktop shortcut** — visible to all users and
  removed with the product on uninstall.
- **Add XenTerm to the system PATH** — appends the install directory to the
  machine PATH so `xenterm.exe` can be started from a terminal.

Silent install and feature selection:

```powershell
# Default install (all three optional integrations enabled)
msiexec /i xenterm-<version>-windows-x86_64.msi /qn

# Custom install directory (INSTALLFOLDER wins over the remembered one)
msiexec /i xenterm-<version>-windows-x86_64.msi /qn INSTALLFOLDER="D:\Apps\XenTerm"

# Skip the PATH entry and the desktop shortcut (REMOVE deselects features)
msiexec /i xenterm-<version>-windows-x86_64.msi /qn ADDLOCAL=ALL REMOVE=CommandLineIntegration,DesktopIntegration

# Repair (reinstalls missing files and shortcuts; it does not re-enable
# integrations the user deselected)
msiexec /fomus "{ProductCode}"

# Silent uninstall (removes program files and installer-owned integrations,
# keeps user data under %APPDATA%)
msiexec /x "{ProductCode}" /qn
```

- **Upgrades** — a fixed UpgradeCode plus a major upgrade replace any older
  XenTerm MSI in place; MigrateFeatures keeps the user's feature choices, and a
  custom install directory is restored from the registry (a command-line
  `INSTALLFOLDER` wins). Upgrade, Change and repair prompt to close a running
  XenTerm or an MCP client holding the executable. When upgrading from an MSI
  built before the feature tree (for example 0.7.3) there is no migrated
  optional-feature state, so all three integrations are installed with their
  defaults, including the PATH entry.
- **Apps & features** — offers Change (re-select optional integrations), Repair
  and Uninstall; the help/update-information links point at the GitHub Releases
  page. The installer itself never checks for or downloads updates (the app's
  startup version check follows the [versioning spec](versioning.md) §8).
- **Registry contract** (64-bit view) — under `HKLM\SOFTWARE\XenTerm`,
  `InstallLocation` records the install directory; `Version` records the full
  app version (the release pipeline writes the `scripts/version.sh` string,
  for example `xt-v0.8.0`; a local build without `XT_VERSION` falls back to
  `-Version`), and `CommandLinePath=1` (DWORD) marks the
  PATH entry as installer-owned. Uninstall removes these values; when upgrading
  from an older MSI that did not record this key (for example 0.7.3), the
  installer falls back to the old product's Add/Remove Programs
  `InstallLocation` (0.7.3 and later MSIs already write that value), so a
  custom install directory is still preserved.
- **PATH ownership** — the installer only appends and only removes the PATH
  entry it wrote itself. If the install directory was already on the system PATH
  before install, it does not claim that entry and uninstall leaves it alone,
  because the installer never added it. The Windows Installer Environment table
  removes by value, so if the user manually adds an identical entry after
  install, uninstall can remove one of the two; unrelated entries are never
  touched. The change applies to newly opened terminals.
- **User data** — uninstall only removes program files, shortcuts, the registry
  values above and its own PATH entry; it never deletes settings, sessions or
  logs under `%APPDATA%\xenterm\XenTerm`.
- **Build** — besides WiX 3.14.1 the build needs `cl.exe` (the MSVC C toolchain
  that the Flutter Windows desktop build already requires). The two immediate
  custom actions are compiled in place and statically link the CRT, so the MSI
  needs no extra runtime and the build downloads nothing. Maintainer details are
  in [packaging/windows/README.md](../packaging/windows/README.md).
- **Known limitations** — artifacts are not code-signed yet, so SmartScreen may
  warn about an unknown publisher; a rebuilt beta MSI with the same
  ProductVersion (and a new ProductCode) replaces the installed same-version
  package through AllowSameVersionUpgrades, matching the beta same-version
  semantics of the [versioning spec](versioning.md) §8 — do not rely on the MSI
  to distinguish different beta builds that share a version number.

### Linux installer

The Linux tarball also ships `install-linux.sh` (source:
`assets/install-linux.sh`) for a managed per-user or system-wide installation:

```bash
tar -xzf xenterm-*-linux-x86_64-desktop.tar.gz
cd xenterm-*-linux-x86_64-desktop

./install-linux.sh --user                      # installs under ~/.local
./install-linux.sh --user --prefix ~/opt/xenterm
./install-linux.sh --user --uninstall          # removes only unchanged files
sudo ./install-linux.sh --prefix /opt/xenterm  # system-wide (no PATH/desktop integration)
```

- Layout: the complete bundle goes to `<prefix>/lib/xenterm/app/`, a launch
  wrapper to `<prefix>/bin/xenterm` (keeping the bundle directory intact), and
  the icon/`.desktop` entry to `<prefix>/share`. The application-menu entry is
  enabled by default.
- `--user` manages PATH by default: it maintains a marked block in
  `~/.profile`/`~/.bash_profile`/`~/.bashrc`/`${ZDOTDIR:-$HOME}/.zshrc`
  (idempotent, never rewrites unrelated content, refuses symlinked rc files) and
  copies the launcher to `xdg-user-dir DESKTOP` (skipped with a warning when the
  command is unavailable). A `:` in the prefix requires `--no-add-to-path`.
- Choices persist in `<prefix>/share/xenterm/installer/options`: a repeat
  install reuses them and explicit `--add-to-path`/`--desktop-shortcut`/
  `--start-menu` (or `--no-*`) override them. Paths may contain spaces and
  non-ASCII characters.
- `--uninstall` verifies the whole SHA-256 manifest before deleting anything: a
  modified file, a replaced symlink or a manifest path outside the fixed layout
  preserves all files and makes the uninstall exit non-zero, so it can never
  half-uninstall. Files not recorded in the manifest are never touched, and an
  uninstall with no managed state is a safe no-op.
- Boundaries: a system install (without `--user`) never guesses a logged-in
  desktop user, so PATH and XDG desktop integration require `--user`; `--user`
  never invokes sudo. The installer only manages its own fixed layout — it does
  not touch distribution packages, `~/.ssh` or user profile data, and an
  uninstall never deletes the user profile. Existing foreign files with the same
  name (wrapper, icon, launcher) are never overwritten; such an install fails
  and preserves the original.
- A custom system prefix (for example `/opt/xenterm`) is not part of the
  default `XDG_DATA_DIRS`, so some desktop environments do not show the menu
  entry; the `--user` default prefix does, or add that prefix's `share`
  directory to `XDG_DATA_DIRS`.

Pushing to `main` publishes a rolling beta preview. `workflow_dispatch` offers
beta, stable (retry publishing a selected tag) and dry-run (build only) modes.
