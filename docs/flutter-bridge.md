# Flutter 前端与 Rust 核心的 FFI 桥

本文描述桌面界面（`apps/xenterm`）与 Rust 服务核心（`crates/xenterm`）之间的桥接
方式，以及新增桥接接口时的约定。

## 决策：进程内 FFI

iOS 不允许应用派生子进程，因此“Rust 侧车进程 + JSON-RPC”无法覆盖全部目标平台；唯一
全平台可行的形态是**进程内 FFI**。当前实现是手写的 C ABI + `dart:ffi` 直连：接口少，
每一处都能逐条审计，不引入代码生成和第二条异步栈。等 API 面稳定后，可以再评估
[flutter_rust_bridge](https://pub.dev/packages/flutter_rust_bridge) 生成类型绑定。

## 组成

```
apps/xenterm/
  lib/bridge/native_bridge.dart   # Dart 侧：加载动态库、类型投影、工作 isolate
  native/src/lib.rs               # xenterm-bridge：唯一对外暴露的 C ABI
  tool/build_native.ps1|.sh       # 构建 bridge 并放到 Flutter 产物旁
  tool/bundle_native.sh           # 发布/运行前放置 bridge 的通用步骤
crates/xenterm/
  src/frontend.rs                 # 核心公开的会话门面（启动、轮询、输入、关闭）
  src/config/                     # 会话库、凭据、导入导出
```

桥接 crate 只做“翻译”：把核心的模型（`Session`、`TermBuffer`、`ResourceSample`、
`Transfer`…）映射为 JSON 或句柄，把 Dart 的输入还原成核心调用。核心 crate 保持零前端
依赖；`arch_guards` 测试继续约束这一点。

## 数据通道约定

- **字符串**：所有结构以 UTF-8 JSON 的 C 字符串跨边界；内存由调用方持有，Dart 侧读取后
  必须调用 `xenterm_string_free` 释放。入参同样由 Dart 分配并以 NUL 结尾。
- **返回值**：写操作返回 `{"ok":true,"id":"…"}` 或 `{"ok":false,"error":"…"}`；Dart 侧
  在 `ok` 为假时抛 `NativeBridgeError`，由页面显示错误与重试。例外是命令栏历史的
  `xenterm_command_history_push` / `xenterm_command_history_clear`：它们返回 `i32`
  状态码（见「终端会话流程」第 6 条）。
- **凭据**：密码、私钥内容、代理凭据不跨桥；会话投影只包含 `has_password` 之类的布尔
  标记，密钥只投影路径、算法、指纹与用途。
- **句柄**：活动会话用 `u64` 句柄标识，由 bridge 维护的映射表分配，Dart 不解释其含义。

## 终端会话流程

1. `xenterm_session_start(id, cols, rows)` 或 `xenterm_session_start_adhoc(json)`
   （本地 Shell、串口临时会话，不写会话库）启动连接，返回句柄。
2. Dart 侧在终端可见、应用前台、窗口动画结束且会话仍打开时，用与 vsync 对齐的帧泵每帧读取
   一次 `xenterm_session_version(handle)`；版本号变化时才调用
   `xenterm_session_snapshot(handle)` 取紧凑快照（`rows[].runs[{t,c,s}]`、光标、模式位、
   状态、提示），避免把整屏数据每帧搬运一次。空闲约 1 秒后帧泵停止，改为 240 ms 的慢速兜底；
   `xenterm_session_grid_version(handle)` 只统计屏幕变化（PTY 输出与 resize），
   资源采样、状态文本等元数据更新不会把终端重新拉回 60 fps。快照的网格部分由核心直接写入
   预分配缓冲区（不再为每个单元格构造 `serde_json::Value`），并在拼接元数据之前释放引擎锁，
   避免阻塞喂 PTY 的泵线程。
3. 键盘输入按 xterm 约定编码后经 `xenterm_session_input` 送入 PTY；粘贴经
   `xenterm_session_paste` 由核心处理 bracketed-paste 与换行归一化；缩放同时调整
   rio-vt 屏幕和传输端（`xenterm_session_resize`）。远端应用请求鼠标上报时，快照的
   `mouseTracking` 为真，界面把按下/拖动/释放/滚轮经 `xenterm_session_mouse` 交给核心；
   **右键是例外**：它被保留给桌面上下文菜单，不转发到远端（否则会同时弹出本地菜单并
   按下远端 TUI 的按钮）。X10 / SGR / UTF-8 编码与 1000/1002/1003 模式过滤都在核心内
   完成（设置 → 终端可关闭转发）。
4. 主机密钥、账号密码、MFA 等连接期提示通过快照回传，界面作答后调用
   `xenterm_session_answer_prompt` 唤醒被暂停的认证流程。远端执行 `rz` 时快照会给出
   `kind="zmodem_files"` 的提示，界面选好本地文件后调用
   `xenterm_session_answer_files` 把路径列表交回核心（空列表即取消）；远端 `sz` 发起接收
   时快照给出 `kind="zmodem_receive"`（含 `name`、`size`），用户接受后才开始落盘，取消或
   120 秒超时后该提示会从快照消失。下载进度通过终端状态栏显示。
5. `xenterm_session_close(handle)` 结束会话并释放缓冲。
6. 命令栏历史走三个 C ABI 函数，返回类型不同：
   - `xenterm_command_history_json() -> *mut c_char`：UTF-8 JSON 字符串（`List<String>`，
     旧到新）；Dart 绑定为 `Pointer<Utf8> Function()`。
   - `xenterm_command_history_push(json) -> i32`：入参为 `{"command":"…"}` JSON 字符串，
     返回状态码，`1` 成功、`0` 失败；Dart 绑定为
     `Int32 Function(Pointer<Utf8>)`。
   - `xenterm_command_history_clear() -> i32`：返回状态码，`1` 成功、`0` 失败；Dart 绑定
     为 `Int32 Function()`。
   命令栏在 UI 线程**同步**调用 `commandHistory` / `pushCommandHistory` /
   `clearCommandHistory`（核心侧是内存操作加一次落盘，耗时可接受），**没有**使用
   `Isolate.run`；`push` 失败时命令栏在输入框下方单独提示，且不会重发命令；`clear`
   失败时保留现有历史列表。
   `Isolate.run` 只用于 WebDAV 手动同步（`xenterm_webdav_sync`）与更新这类网络/磁盘慢操作，
   结果以 JSON 返回。
7. 更新的一条龙由三个函数组成，URL 与安装路径都不经过界面：
   - `xenterm_check_update() -> *mut c_char`：JSON，除 `current/latest/available/url/message`
     外还返回本次可下载的 `download_url`、`asset_name`、`asset_size`、`asset_sha256`（无可安装
     产物时为空），核心同时把它保存为后续下载的唯一来源。
   - `xenterm_update_download_start() -> i32`：无参数，启动核心线程下载上次检查选中的产物；
     `1` 表示已开始。进度与结果用 `xenterm_update_download_status() -> *mut c_char` 轮询：
     `{"state":"idle|downloading|ready|failed","received","total","path","error"}`（进程内内存
     快照，可 1 秒轮询一次）。
   - `xenterm_update_install() -> *mut c_char`：校验下载文件的大小与 SHA-256 后按平台安装，
     返回 `{"ok":true,"message":...}` 或 `{"ok":false,"error":...}`；Windows 启动 MSI 后由界
     面退出进程、macOS 替换 App bundle、Linux 执行包内安装脚本/包管理器。

SFTP 是同一模式的第二条通道：`xenterm_sftp_start/version/snapshot/list/refresh/
download/upload/mkdir/delete/toggle_tree/close/answer_prompt`，目录树与传输进度都在
快照里，界面只负责展示与发起操作。

## 线程与阻塞

- `ConfigStore::load` 会触达系统钥匙串和 SQLite，所有会话库、设置、导入导出、已知主机、
  密钥、日志等读写都在 `Isolate.run` 中执行，不阻塞 UI 线程。命令栏历史是例外：它由
  命令栏在 UI 线程同步读写（见「终端会话流程」第 6 条），因为那一笔写入只是内存更新加
  一次很小的落盘。
- 会话的传输与泵线程运行在 bridge 持有的 tokio runtime 上（与核心使用同一 tokio 版本）。
- 轮询只读取版本计数器（整屏与网格两个原子计数），界面刷新不产生跨线程回调风暴。

## 配置与数据目录

bridge 在进程内只初始化一次核心存储。若启动时设置了 `XENTERM_DATA_DIR` 或
`--data-dir`，bridge 会在第一次读会话库/已知主机之前固定该显式配置目录；未设置时按
“便携优先 → 系统配置目录”解析，与 CLI 的启动顺序一致。

## 构建与放置

```bash
cargo build --release -p xenterm-bridge
bash apps/xenterm/tool/bundle_native.sh
```

- Windows 产物为 `xenterm_bridge.dll`，macOS/Linux 为 `.dylib`/`.so`；发布包中它必须与
  Flutter 可执行文件位于同一目录（macOS 在 App bundle 的 `Contents/Frameworks`）。
- 开发时可用环境变量 `XENTERM_BRIDGE_PATH` 覆盖查找路径。
- 找不到 bridge 时，Dart 侧抛出明确错误，界面显示错误页而不是静默失败。

## 测试

```bash
cargo test -p xenterm-bridge        # bridge 的会话、SFTP、导入导出、设置等契约
cd apps/xenterm && flutter test     # 终端渲染、页面与组件契约
```

widget 测试使用注入的样本数据与 loader（例如 `kSampleHosts`、假的串口枚举），生产
数据通过真实 bridge 读取；两者不混用。

## 修改桥接接口时的检查清单

- 新能力是否能放进核心的现有门面（`frontend.rs`）而不是复制核心逻辑？
- 返回的数据是否只包含界面需要的字段？凭据是否仍然不跨桥？
- 失败是否返回结构化错误，而不是 panic 或空字符串？
- 是否需要 `Isolate.run`（触达磁盘、钥匙串、SQLite）？
- 是否同时更新了 `native_bridge.dart` 的 DTO、页面调用和 `cargo test -p xenterm-bridge`
  的契约测试？
