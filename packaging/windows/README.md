# Windows MSI 安装器（维护者说明）

本目录保存 XenTerm Windows 按机器安装包（MSI）的 WiX 源文件。用户侧的安装、可选功能、
静默参数与升级语义见 [docs/release.md](../../docs/release.md) 的〈Windows 安装器〉小节；
本文面向维护者，说明文件布局、构建依赖、注册表契约、自定义动作、测试入口与安全边界。

## 文件清单

| 文件 | 作用 |
| --- | --- |
| `main.wxs` | WiX 3.14 产品定义：FeatureTree、目录、快捷方式、PATH 环境变量、ARP 属性、升级策略与自定义动作调度。 |
| `installer_actions.c` | 两个立即自定义动作（`RestoreInstallLocation` / `PreserveForeignPath`），编译成 `installer_actions.dll` 后以二进制自定义动作嵌入 MSI。 |
| `LICENSE.rtf` | 安装向导的许可证页（`WixUILicenseRtf`）。 |
| `../../apps/xenterm/tool/package_windows_installer.ps1` | 构建脚本：暂存 Flutter bundle、`heat.exe` 收割文件、`candle`/`light` 链接 MSI。 |
| `../../scripts/install-wix.ps1` | 安装固定版本 WiX Toolset 3.14.1，并返回其 `bin` 目录。 |

`main.wxs`、`installer_actions.c` 与构建脚本里的注册表键、组件 ID、环境变量名是同一份
契约，改动时必须同步（静态契约测试会检查）。

## 构建

前置：

- Flutter Windows release bundle（默认 `apps/xenterm/build/windows/x64/runner/Release`），
  且已由 `apps/xenterm/tool/bundle_native.sh` 放入 `xenterm_bridge.dll`。
- WiX Toolset 3.14.1：先执行一次 `pwsh scripts/install-wix.ps1`，或用 `-WixBin` 指定包含
  `candle.exe`/`light.exe`/`heat.exe` 的目录。
- MSVC C 工具链 `cl.exe`：Flutter Windows 桌面构建本身已要求 VS C++ 工具链。脚本优先使用
  当前环境的 `cl.exe`（x64 开发者命令提示符），否则通过 `vswhere` 定位 VS 安装并调用
  `vcvars64.bat`；也可以用 `-InstallerActionsDll` 直接传入预编译的自定义动作 DLL。动作 DLL
  以 `/MT` 静态链接 CRT，MSI 不依赖 VC++ 运行库。

```powershell
pwsh scripts/install-wix.ps1                                  # 只装一次
pwsh apps/xenterm/tool/package_windows_installer.ps1 -Version v0.8.0
# 产物默认写到仓库根：xenterm-v0.8.0-windows-x86_64.msi
```

常用参数：

| 参数 | 说明 |
| --- | --- |
| `-Version` | 必填。产物文件名，如 `v0.8.0`、`beta-56554d7`。发布流水线会导出 `XT_VERSION`（`scripts/version.sh` 的规范串，如 `xt-v0.8.0`），此时 ARP/注册表 `Version` 记录该规范串；本地未设置 `XT_VERSION` 时回退为 `-Version` 的值。 |
| `-ProductVersion` | MSI `ProductVersion`（`X.Y.Z`；X/Y ≤ 255，Z ≤ 65535）。默认取 `-Version` 的三段数字，否则取 `crates/xenterm/Cargo.toml` 的版本。 |
| `-BundleDir` / `-OutputDir` | Flutter bundle 目录 / MSI 输出目录。 |
| `-WixBin` | WiX 3.14.1 的 `bin` 目录。 |
| `-InstallerActionsDll` | 复用已编译的自定义动作 DLL，而不是就地调用 `cl.exe`。 |
| `-DryRun` | 只校验输入并打印计划执行的工具链命令，不写文件、不调用构建工具。 |
| `-KeepWorkDir` | 保留 `target/wix/installer`（暂存文件与 WiX 中间产物）便于排错。 |

真实构建会先把 bundle 暂存到 `target/wix/installer/stage`（排除 `config/`、`*.pdb` 与
旧产物名 `xenterm_app.exe`），再把 `README*.md`、`CHANGELOG.md`、`THIRD_PARTY_NOTICES.md`
和 `version.json` 一并放进安装包，然后用 `heat.exe` 收割文件列表，`candle.exe`/`light.exe`
输出 MSI。`light.exe` 只抑制 `ICE60`（第三方 Flutter/插件 DLL 缺少语言列），`ICE61` 保持
可见，用于盯住 `AllowSameVersionUpgrades` 的版本窗口。

## 目录与功能布局

- 安装目录：`INSTALLFOLDER` 默认是 `ProgramFiles64Folder\XenTerm`，不写死盘符或绝对路径；
  可在安装向导 Customize 页选中主程序后点 *Browse* 修改，也可用命令行 `INSTALLFOLDER`
  覆盖。
- 快捷方式：`ProgramMenuFolder\XenTerm`（所有用户开始菜单）与 `DesktopFolder`（per-machine
  包下解析为所有用户桌面 / Public Desktop）。
- 功能树（Feature ID 是升级契约，`MigrateFeatures` 依赖它，不要改名）：

| Feature ID | 内容 | 默认 | 组件 |
| --- | --- | --- | --- |
| `MainProgram` | 应用本体（必需，`Absent="disallow"`，`ConfigurableDirectory="INSTALLFOLDER"`） | 选中 | 收割的 `XenTermFiles` + `InstallStateRegistry` |
| `CommandLineIntegration` | 系统 PATH 条目 | 选中 | `CommandLinePath` |
| `StartMenuIntegration` | 开始菜单快捷方式 | 选中 | `StartMenuShortcut` |
| `DesktopIntegration` | 桌面快捷方式 | 选中 | `DesktopShortcut` |

三项可选集成都挂在 `MainProgram` 之下且 `Level="1"`，所以首次安装默认全选；父功能未被
选中时子功能不会残留。

## 注册表契约

| 键 / 值 | 类型 | 写入组件 | 用途 |
| --- | --- | --- | --- |
| `HKLM\SOFTWARE\XenTerm` → `InstallLocation` | REG_SZ | `InstallStateRegistry`（keypath） | 记录实际安装目录；`PREVIOUSINSTALLFOLDER` 通过 RegistrySearch 读取它，供升级、修复与 Change 恢复目录。 |
| `HKLM\SOFTWARE\XenTerm` → `Version` | REG_SZ | `InstallStateRegistry` | 完整应用版本（`$(var.AppVersion)`：发布构建来自 `XT_VERSION`，如 `xt-v0.8.0` 或 `xt-beta-<hash>-T<ts>`；本地构建回退为 `-Version`），不是 `ProductVersion`。 |
| `HKLM\SOFTWARE\XenTerm` → `CommandLinePath` | REG_DWORD `1` | `CommandLinePath`（keypath） | PATH 条目归属标记：`1` 表示这条 PATH 条目由本安装器写入。 |
| `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{ProductCode}` → `InstallLocation` | REG_SZ | `SetARPInstallLocation` 动作 | 应用和功能里的安装位置；升级旧 MSI（0.7.3 起已写入该值）且稳定键不存在时也作为回退来源。 |
| `HKCU\Software\XenTerm` → `StartMenuShortcut` / `DesktopShortcut` | REG_DWORD `1` | 两个快捷方式组件（keypath） | ICE38/43/57 要求快捷方式组件的 keypath 位于用户配置单元，因此 per-machine 包也用 HKCU 作 keypath；随组件卸载删除。 |

安装器自身按 64 位视图写入；`installer_actions.c` 读取旧值时先查 64 位、再回退 32 位，
以兼容更早的包。ARP 的 `DisplayVersion` 来自 `ProductVersion`（三段数字），`ARPCOMMENTS`
与注册表 `Version` 保留完整应用版本；产品没有设置 `ARPNOMODIFY`/`ARPNOREPAIR`/
`ARPSYSTEMCOMPONENT`，所以应用和功能会显示 Change 与 Repair；`ARPHELPLINK`、
`ARPURLINFOABOUT`、`ARPURLUPDATEINFO` 指向仓库/Releases（安装器本身不做自动更新，
更新 = 安装新版本 MSI）。

## 自定义动作

两个动作都在 `installer_actions.c` 中实现，作为二进制自定义动作（`Binary` + `DllEntry`）
嵌入 MSI。它们只读取注册表、调整 MSI session；文件、注册表和环境变量的实际写入仍由
Windows Installer 的事务完成。

| 动作 | 调度位置 | 作用 |
| --- | --- | --- |
| `RestoreInstallLocationAction` → `RestoreInstallLocation` | `InstallUISequence` 与 `InstallExecuteSequence` 中 `AppSearch` 之后，条件 `NOT INSTALLFOLDER` | 命令行为空时，依次用 `PREVIOUSINSTALLFOLDER`（RegistrySearch 到的旧安装目录）和旧产品 ARP `InstallLocation` 恢复 `INSTALLFOLDER`。命令行 `INSTALLFOLDER` 始终优先。 |
| `PreserveForeignPathAction` → `PreserveForeignPath` | `InstallExecuteSequence` 中 `InstallValidate` 之前，条件 `1` | PATH 组件本次计划安装且此前未安装时：若注册表已有本产品 `CommandLinePath=1` 且 `InstallLocation` 指向同一目录，视为继承归属；否则若机器 PATH 已包含该目录，则把 `CommandLinePath` 组件置为 absent，安装和卸载都不碰这条既有条目。 |
| `SetARPInstallLocation`（属性型） | `InstallExecuteSequence` 中 `CostFinalize` 之后，条件 `NOT REMOVE` | 把 `ARPINSTALLLOCATION` 设为 `[INSTALLFOLDER]`。 |

此外 `util:CloseApplication` 在 `WIX_UPGRADE_DETECTED OR (Installed AND NOT REMOVE~="ALL")`
时提示关闭正在运行的 `xenterm.exe`（以及占用它的 MCP 客户端）；卸载路径不弹这个提示，
避免静默卸载被阻塞。

## 静默参数

```powershell
# 默认安装（三项可选集成全选）
msiexec /i xenterm-<版本>-windows-x86_64.msi /qn /norestart

# 自定义安装目录
msiexec /i xenterm-<版本>-windows-x86_64.msi /qn /norestart INSTALLFOLDER="D:\Apps\XenTerm"

# 功能选择：ADDLOCAL 选装、REMOVE 取消
msiexec /i xenterm-<版本>-windows-x86_64.msi /qn ADDLOCAL=ALL REMOVE=CommandLineIntegration,DesktopIntegration
msiexec /i xenterm-<版本>-windows-x86_64.msi /qn ADDLOCAL=MainProgram   # 只装主程序

# 修复与卸载
msiexec /fomus "{ProductCode}"
msiexec /x "{ProductCode}" /qn

# 需要诊断时追加日志
msiexec /i xenterm-<版本>-windows-x86_64.msi /qn /l*v install.log
```

| 参数 / 选项 | 作用 |
| --- | --- |
| `/i <msi>`、`/x <msi 或 ProductCode>` | 安装/升级、卸载。 |
| `/qn`、`/norestart` | 无界面静默执行、不自动重启。 |
| `INSTALLFOLDER="D:\Apps\XenTerm"` | 覆盖安装目录；优先于注册表里记住的旧目录。 |
| `ADDLOCAL=<Feature,...>`、`REMOVE=<Feature,...>` | 选择/取消可选功能，ID 见上文功能树。 |
| `/fomus "{ProductCode}"`、`/f{p\|o\|m\|u\|s}` | 修复；`o` 重装缺失/旧文件、`m`/`u` 重写机器/用户注册表、`s` 重装快捷方式。 |
| `/l*v <日志>` | 详细日志，排查安装失败时使用。 |

升级没有独立命令：安装更高 `ProductVersion` 的 MSI 即触发 major upgrade（固定
UpgradeCode + `AllowSameVersionUpgrades`，见下）。`{ProductCode}` 每次构建都会重新生成，
可在 `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall` 下按 `DisplayName` 找到
（键名就是 ProductCode）；卸载也可以直接传 MSI 路径：
`msiexec /x xenterm-<版本>-windows-x86_64.msi /qn`。

## 测试入口

- `tests/windows_installer_test.py` —— 静态契约测试，解析 `main.wxs`、
  `installer_actions.c`、构建脚本与 CI/release workflow，检查：per-machine 身份、
  MajorUpgrade 属性、无写死绝对路径、功能树 ID 与默认选中、注册表记录、自定义动作调度、
  ARP 维护入口、卸载只碰自有条目、构建脚本仍用 `cl.exe`、CI 仍运行两个测试等。任何平台
  （含 Linux CI）都能运行，改完 WiX/脚本后先在本地跑：

  ```bash
  python3 tests/windows_installer_test.py
  ```

- `tests/windows_installer_e2e.ps1` —— 真实生命周期回归，只能在一次性、带管理员权限的
  Windows runner 上运行（需要真实 `msiexec` 并会修改机器 PATH）。CI 的
  `windows-installer` job 传入 `-MsiV1`/`-MsiV2`（构建脚本现场生成的两个版本）调用它；
  脚本自身会用 `GITHUB_ACTIONS` 与管理员检查阻止本地误跑，失败时把日志留在
  `$env:RUNNER_TEMP/xenterm-msi-*`，job 会作为 artifact 上传。覆盖：默认安装（安装目录从
  注册表读取、快捷方式指向正确目标）、静默功能选择（`REMOVE=DesktopIntegration` 与
  `ADDLOCAL=MainProgram`）、Change 双向切换（`REMOVE`/`ADDLOCAL=DesktopIntegration`）、
  修复（不重新启用用户取消的功能）、保留自定义目录
  与功能选择的升级（含从没有稳定注册表键的旧 MSI 升级时回退读取 ARP `InstallLocation`）、
  PATH 归属（预先存在的条目不被接管/删除）、用户数据保留与静默卸载。

本地改完 `main.wxs` 后至少跑一次 `-DryRun` 和静态测试，真实生命周期交给 CI；发布流水线
（`.github/workflows/release.yml`）会为真实版本构建 MSI 并附加到 Release。

## 安全边界与已知限制

- **不写死路径**：安装目录、开始菜单、桌面分别由 `ProgramFiles64Folder`、
  `ProgramMenuFolder`、`DesktopFolder` 系统属性解析；快捷方式目标为
  `[INSTALLFOLDER]xenterm.exe`。
- **PATH 只拥有自己的条目**：安装器只追加、也只删除 `CommandLinePath` 组件写入的那一条。
  `PreserveForeignPath` 保证安装前已存在的同目录条目不会被接管，卸载也不会误删。
  Windows Installer 的 Environment 表按值删除，无法区分安装后用户手工加入的完全同名条目；
  无关 PATH 条目不受影响。
- **用户数据**：MSI 只安装只读程序文件，配置与会话数据在
  `%APPDATA%\xenterm\XenTerm\config`；卸载不删除用户数据。需要“配置在程序旁边”的布局时
  用便携 zip，而不是 MSI。
- **从旧 MSI 升级**：feature tree 之前的 MSI（如 0.7.3）没有可迁移的可选功能状态，
  升级后三项可选集成全部按默认安装（包括 PATH）；新版本的升级则会迁移用户的选择。
- **beta 同版本重建**：`AllowSameVersionUpgrades="yes"` 让 `ProductVersion` 相同、但
  `ProductCode` 不同的重建包覆盖已安装的同版本包，ARP 中始终只有一条记录。这与
  [版本号规范 §8](../../docs/versioning.md) 的 beta 语义一致：同一版本号的不同 beta 构建
  对 Windows Installer 不可区分，不要用它区分 beta；需要回退旧版本时只能先卸载再安装目标版本（降级会被 DowngradeErrorMessage 拒绝）。
- **签名**：当前 MSI 产物未代码签名（SignPath Foundation 申请中），SmartScreen 可能提示
  未知发布者；发布流水线没有单独的 MSI 签名步骤，签名获批后需要另行接入。
- **无自动更新**：安装器不检查、不下载更新；更新 = 安装新版本 MSI 的 major upgrade。
  客户端的版本检测语义见[版本号规范 §8](../../docs/versioning.md)。
- **界面语言**：`light -cultures:en-us`，WiX UI、许可证页与功能标题目前只有英文。

## 改动检查清单

- 不改 `UpgradeCode`；`ProductCode` 保持 `Id="*"`（每次构建重新生成）。
- 不为已有组件改 GUID 或 Feature ID；新增可选集成时沿用“挂在 `MainProgram` 下、
  `Level="1"`、`AllowAdvertise="no"`”的模式，并同步更新静态契约测试。
- 改注册表键/PATH 归属逻辑时，同时更新 `main.wxs`、`installer_actions.c` 与本文档。
- 同步更新 `docs/release.md` 的用户侧说明与 `CHANGELOG.md` 的 `[Unreleased]`。
