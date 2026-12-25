# 移动端（Android / iOS）预览

## 定位

移动端复用同一套 Rust 核心与 Flutter UI：SSH / Telnet / SFTP、会话库、密钥、
Known Hosts、日志、快捷命令与资源监控都是共享代码。差异只在窗口与输入：

| | 桌面 | 移动 |
| --- | --- | --- |
| 窗口 | 自绘标题栏、拖拽/最小化/最大化、窗口管理器 | 无，使用系统 SafeArea |
| 导航 | 左侧 182px 导航栏 | 汉堡按钮 + 覆盖式抽屉 |
| 输入 | 硬件键盘（`HardwareKeyboard`） | 软键盘（IME）+ 终端按键条（Esc/Tab/Ctrl/方向键…） |
| 菜单 | 右键 | 长按 |
| 更新 | GitHub Releases 一键下载安装 | 走应用商店（一键更新入口隐藏） |
| 会话类型 | SSH / Telnet / 本地 Shell / 串口 | SSH / Telnet（本地 Shell、串口无 PTY/串口后端） |
| MCP / WebDAV | 可用 | 桌面专属功能，界面给出说明 |

当前里程碑目标是 **可构建、可连接 SSH 终端与 SFTP 的预览版**，尚未配置签名、商店
发布与真机回归。Android split APK 与未签名 iOS IPA 随 GitHub Release 一起发布，
命名与签名说明见下文〈发布（Releases）〉。

## 架构

```
Flutter (Dart) ──dart:ffi──> libxenterm_bridge
                               ├─ Android: .so（jniLibs/<abi>）
                               └─ iOS: .a 静态库链接进 Runner，DynamicLibrary.process()
                                      ↓
                               Rust 核心 (crates/xenterm)
```

- Rust 侧：`crates/xenterm` 的特性 `local-pty` / `serial` 只在桌面构建开启；移动端用
  `--no-default-features` 构建 `xenterm-bridge`，因此不编译 `portable-pty`（termios 无
  Android 后端）、`serialport`、MCP 服务与系统钥匙串后端。凭据使用 profile 文件内的
  加密存储（移动端数据目录由 `path_provider` 指定并通过 `xenterm_set_data_dir` pin 住）。
- Dart 侧：`lib/platform/platform.dart` 统一平台判断；`window_manager` 只在桌面调用；
  移动端数据目录在 `prepareCoreStorage()` 中解析，并在每个工作 isolate 里于首次访问
  store 之前 pin 住。

## 构建

### Android

前置：JDK 17+、Android SDK（platform 36、build-tools 36）、NDK 28.2.13676358，
以及 Rust 的 Android targets：

```bash
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
export ANDROID_SDK_ROOT=/path/to/android-sdk
cd apps/xenterm
flutter build apk --release --split-per-abi
```

`android/app/build.gradle.kts` 在 `preBuild` 前执行 `tool/build_android_native.sh`，
用 NDK 交叉编译 `xenterm-bridge` 并把 `libxenterm_bridge.so` 放进
`jniLibs/<abi>/`，APK 因此自带核心。只想验证 Rust 侧时可单独运行该脚本。

桥接库内含 C++ 代码（`rio-vt` 的 `simdutf` 终端解析器），NDK 默认把它链接到共享
C++ 运行时。Android 平台不提供 `libc++_shared.so`，所以脚本会读取 `.so` 的
`NEEDED` 条目，把 NDK sysroot 里的 `libc++_shared.so` 一并放进 `jniLibs/<abi>/`；
APK 少了它会在 `dlopen` 时报 `library "libc++_shared.so" not found`。CI 的
Android 作业会检查 split APK 同时包含 `libxenterm_bridge.so` 与
`libc++_shared.so`。

### iOS

前置：macOS + Xcode 命令行工具、Rust targets：

```bash
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
cd apps/xenterm
# 真机安装需要 Development Team 与 Provisioning Profile；没有签名身份时
# 用模拟器 debug 构建验证编译与静态库链接（模拟器不支持 release）：
flutter build ios --debug --simulator
```

Xcode 的 `Build Rust Bridge` 阶段（`Runner.xcodeproj`）在编译前运行
`tool/build_ios_native.sh`，把静态库写入 `ios/Frameworks/libxenterm_bridge.a` 并以
`-force_load` 链接；Dart 端用 `DynamicLibrary.process()` 取符号。

没有 Apple Developer 账号时也可以产出**未签名真机包**，Release 工作流使用的就是这条
路径：

```bash
# 真机构建需要 Development Team；占位值只用于通过 Flutter 的校验，
# --no-codesign 让 Xcode 不做签名，产物需用户自行签名后才能安装。
cd apps/xenterm
FLUTTER_XCODE_DEVELOPMENT_TEAM=XENTRMDEMO \
  flutter build ios --release --no-codesign \
  --build-name=0.9.0 --build-number=1
```

CI 的 `iOS build (simulator)` 作业只做模拟器 debug 构建验证；Release 的
`iOS IPA (unsigned)` 作业构建 arm64 真机 app 并打包成 `Payload/Runner.app` 的
未签名 IPA。上架 App Store 仍需 Apple Developer 账号与 Provisioning。

iOS 不需要随包携带 C++ 运行时：C++ 代码链接的是系统自带的 libc++
（`OTHER_LDFLAGS` 已加 `-lc++`），没有 `libc++_shared.so` 这一层；`Runner` 二进制
只依赖系统 dylib。

Release 构建会 strip/dead-strip 未被引用的全局符号，只靠 `-force_load` 时真机 Release
的 `Runner` 里会找不到 FFI 入口（`DynamicLibrary.process()` 运行期失败）。因此
`OTHER_LDFLAGS` 在 `-force_load` 之后还加了 `-Wl,-export_dynamic`，保留并导出全部
force-loaded 符号。CI 的 `iOS build (simulator)` 与 Release 的 `iOS IPA (unsigned)`
都会检查承载代码的二进制含 `_xenterm_check_update`、链接系统 `libc++` 且不引用
`libc++_shared`。

### 发布（Releases）

`.github/workflows/release.yml` 在桌面构建之外新增两个移动端作业，产物与桌面包
一起挂到同一个 GitHub Release（稳定 `vX.Y.Z` tag 与滚动 `beta`）：

- `Android APK`：Ubuntu + JDK 21 + NDK 28 + 三个 Rust target，
  `flutter build apk --release --split-per-abi`，校验后重命名为
  `xenterm-<version>-android-arm64-v8a.apk`、`...-armeabi-v7a.apk`、
  `...-x86_64.apk`。
- `iOS IPA (unsigned)`：macOS 15，`flutter build ios --release --no-codesign`
  构建 arm64 真机 app，校验 bridge 符号与系统 libc++ 后打包为
  `xenterm-<version>-ios-arm64-unsigned.ipa`。

`<version>` 与桌面包一致：稳定版为 `vX.Y.Z`，beta 为 `beta-<hash7>`。
移动端产物**未签名**（Android 用模板的 debug keystore，iOS 完全未签名）：Android APK
可直接安装；iOS IPA 需要用自己的证书/描述文件重签（如 Sideloadly、AltStore 或
Xcode），或后续获得 Apple Developer 账号后由发布流水线签名。商店上架不在当前范围。

Android 的 debug 签名由每个 CI runner 自动生成：同一构建的 `arm64-v8a`、`armeabi-v7a`、
`x86_64` APK 共用同一把密钥，但**不同构建之间不保证签名一致**。因此新版预览 APK 可能
无法覆盖安装旧版，需要先卸载旧版（应用本地数据会丢失）。如果希望预览通道支持原位
升级，需要配置固定的私有 release keystore 签名，而不是依赖 debug keystore。

### CI

`.github/workflows/ci.yml` 新增两个作业（与桌面并行）：

- `Android build`：Ubuntu + JDK 21 + NDK 28 + 三个 Rust target，
  `flutter build apk --release --split-per-abi`，上传 `android-apk`。
- `Android build` 构建后会核对每个 split APK 同时包含 `libxenterm_bridge.so` 与
  `libc++_shared.so`；`iOS build (simulator)` 构建后会核对 `Runner` 链入了 bridge
  符号且没有 `libc++_shared` 引用。
- `iOS build (simulator)`：macOS 15 + `flutter build ios --debug --simulator`，
  上传 `ios-app`（Runner.app 的 zip）。模拟器只支持 debug；真机签名构建需要
  Development Team，公开 runner 没有签名身份。

## 已知限制

- 没有模拟器/真机自动化测试；CI 只验证编译与打包。
- 软键盘输入通过 `TextInputClient` + 差异发送实现：组合输入（拼音/日文）在候选词
  确认后才发送，删改按 DEL 发送；尚未覆盖所有 IME 边界（例如部分输入法的长按删词）。
- 终端缺少鼠标追踪场景（触屏不做 hover），但点击/拖动仍按网格上报给请求鼠标的 TUI。
- 本地 Shell、串口、WSL、一键更新、MCP 服务、WebDAV 同步为桌面专属，移动端隐藏或
  显示“仅桌面可用”。
- Android release 仍使用 debug 签名（模板默认，且每次 CI 构建的 debug keystore 不保证
  相同）；发布到商店或需要跨构建原位升级前，需要配置固定的私有 release keystore。
- iOS 未设置 App Group/钥匙串访问组，凭据保存在应用沙盒内的加密 profile 中；
  Release 提供的是未签名 IPA，安装前需要自行签名。
