# 渲染后端与性能验证 / Rendering backend & performance checks

**简体中文** | [English](#english)

桌面端每个平台用的光栅化后端不一样，性能结论只在“同一后端 + Release/Profile + 目标
DPI”下才可比。本页记录当前的渲染后端定策、A/B 复测命令、Skia 的 SkSL 预热流程和 4K/DPI
复测矩阵，改动渲染路径或声称“变快了”时请按这里的步骤取证。

## 1. 渲染后端矩阵

| 平台 | Flutter 3.50.2 默认 | 本项目配置 | 备注 |
| --- | --- | --- | --- |
| macOS | Impeller | `macos/Runner/Info.plist` 显式 `FLTEnableImpeller = true` | 3.47 起默认 Impeller；显式声明使 A/B 只改一行 |
| Windows | Impeller | `windows/runner/main.cpp` 显式 `set_impeller_switch(ImpellerSwitch::Enabled)` | 3.47 起默认 Impeller；钉死默认值，避免引擎默认值翻转悄悄改变观感 |
| Linux | Skia | 无额外配置 | Linux 尚未默认 Impeller；**SkSL 预热只对 Linux 有意义** |

因此：

- 终端、SFTP、标题栏这类重度自绘（`CustomPainter` + `drawRect` + `TextPainter`）在
  Windows/macOS 上应优先按 Impeller 的行为评估；
- 旧结论如果来自 Skia 版本或 Flutter < 3.47，不能直接沿用；
- 任何“掉帧修好了”的结论必须在目标平台的当前后端上重新采集。

## 2. A/B 复测命令

前端切换（同一份代码，只改渲染器）：

```sh
# Windows：关闭 Impeller 跑一轮（临时验证用，不改仓库）
flutter run -d windows --profile --no-enable-impeller \
  --dart-define=XENTERM_FRAME_STATS=true

# macOS：同上
flutter run -d macos --profile --no-enable-impeller \
  --dart-define=XENTERM_FRAME_STATS=true

# Linux：默认就是 Skia，无需开关
flutter run -d linux --profile --dart-define=XENTERM_FRAME_STATS=true
```

要做发布包级别的比较，按平台把开关落到配置里再 `flutter build <platform> --release`：

- Windows：把 `main.cpp` 的 `ImpellerSwitch::Enabled` 改成 `Disabled`（只用于 A/B，不要提交）；
- macOS：把 `Info.plist` 的 `FLTEnableImpeller` 改成 `<false/>`（同上，不要提交）。

## 3. Skia：SkSL 抓取与打包

Impeller 平台不需要这一步（它没有 Skia 的运行时 shader 编译）。Linux 仍然走 Skia，
首次打开菜单、抽屉、弹层时的模糊/阴影可能触发 shader 编译卡顿，处理流程：

```sh
# 1) 用脚本抓一次“覆盖主要交互”的 SkSL：
#    打开/关闭菜单、抽屉、设置各标签、终端、SFTP、日志查看器
apps/xenterm/tool/fetch_sksl.sh linux /tmp/xenterm.sksl.json

# 2) 打包进 Release 构建（bundle 内会带上 shader 缓存，首用不再现编译）
cd apps/xenterm
flutter build linux --release --bundle-sksl-path=/tmp/xenterm.sksl.json
```

注意：

- 抓取必须用 `--profile`，debug 的渲染路径和组合方式不同，抓到的 shader 集合不可用；
- `--cache-sksl` 只记录**实际绘制过**的 shader，脚本没走到的界面等于没预热；
- SkSL 与 GPU/驱动相关，CI 机器上抓的缓存只用于对应的构建产物验证，跨机器复用价值有限；
- 仓库不跟踪 SkSL 文件（机器相关、体积大），CI 目前只保留构建注释，不自动打包。

## 4. 4K / DPI 复测矩阵

界面按逻辑像素布局，但光栅化开销随物理像素增长：4K + 200% 缩放等于 4 倍像素量。
声称“流畅”至少覆盖：

| 场景 | 分辨率 | DPI/缩放 | 关注点 |
| --- | --- | --- | --- |
| Windows 4K @150% | 3840×2160 | 1.5 | 抽屉/分割线 1px 缝隙、终端 cell 取整 |
| Windows 4K @200% | 3840×2160 | 2.0 | 自绘文本清晰度与 raster 时间 |
| Windows 1080p @100% | 1920×1080 | 1.0 | 基线 |
| macOS Retina | 内置屏默认 | 2.0 | Impeller 下的窗口 resize/zoom |
| Linux HiDPI | 2560×1440 或 4K | 2.0 | Skia + SkSL 预热前后对比 |
| 最小窗口 | 940×600 | 1.0 | 响应式布局不溢出、不重建风暴 |

Windows 已声明 `PerMonitorV2`（`windows/runner/runner.exe.manifest`），跨屏拖动时 DPR 会变，
复测时把窗口拖到不同缩放的屏幕再观察一帧数据。

## 5. 帧数据采集（FRAMESTATS）

```sh
# Profile 构建（与 Release 的渲染路径一致，保留 timing 回调）
flutter run -d <platform> --profile --dart-define=XENTERM_FRAME_STATS=true
# 或打包后运行带该 define 的 release/profile 产物
```

每 60 帧输出一行，字段含义：

- `build_p50/p90/p95/max`：UI 线程构建耗时（ms）；
- `raster_p50/p90/p95/max`：光栅线程耗时（ms）；
- `total_p50/p95`：**同一帧** build+raster 之和的分位（不是两列各自排序后相加）；
- `over16/over32`：按同一帧总和统计的掉帧数；
- `mode` / `dpr` / `refresh`：构建模式、设备像素比、屏幕刷新率——比较两份数据前先确认这三项一致。

判定标准：

- 只认 `mode=profile` 或 `release` 的数据；debug 构建的帧时间没有参考意义；
- 交互脚本（打开抽屉、滚动列表、终端输出、SFTP 列表刷新）下不应出现 `over32` 持续增长；
- 提交性能改动时附上改动前后的 FRAMESTATS 行、设备/系统/DPI 与后端组合。

---

## English

Every desktop platform rasterises differently, so a performance claim only means
something when it names the backend, the build mode (profile/release) and the
DPI it was measured at. This page records the renderer decision per platform,
the A/B commands, the Skia SkSL warm-up flow and the 4K/DPI matrix used for
render-path changes.

### Backend matrix

| Platform | Flutter 3.50.2 default | XenTerm configuration | Notes |
| --- | --- | --- | --- |
| macOS | Impeller | `FLTEnableImpeller = true` in `macos/Runner/Info.plist` | Default since 3.47; explicit so the A/B is a one-line flip |
| Windows | Impeller | `set_impeller_switch(ImpellerSwitch::Enabled)` in `windows/runner/main.cpp` | Default since 3.47; pinned so an engine default flip cannot change the app silently |
| Linux | Skia | none | Impeller is not the Linux default; **SkSL warm-up only matters here** |

Anything measured before Flutter 3.47 or on Skia does not transfer: the terminal,
SFTP browser and title bar are heavy custom painters, and Impeller's behaviour
for `drawRect`/`TextPainter` differs from Skia's. Re-measure on the target
platform and backend before claiming a fix.

### A/B runs

Use `flutter run -d <platform> --profile --no-enable-impeller
--dart-define=XENTERM_FRAME_STATS=true` for a quick toggle, or flip the platform
setting (`ImpellerSwitch::Disabled` / `FLTEnableImpeller=false`) for a packaged
release A/B. Do not commit the flipped value — it exists to compare.

### Skia SkSL capture and bundling

```sh
apps/xenterm/tool/fetch_sksl.sh linux /tmp/xenterm.sksl.json
cd apps/xenterm
flutter build linux --release --bundle-sksl-path=/tmp/xenterm.sksl.json
```

`--cache-sksl` only records shaders that actually painted, so the capture run
must open menus, drawers, settings tabs, the terminal, SFTP and the log viewer.
Capture in profile mode only, and treat the file as machine/GPU specific (it is
not tracked in the repository). Impeller platforms do not need this.

### 4K / DPI matrix

Cover at least 3840×2160 @150% and @200% on Windows, Retina 2× on macOS, a 2×
Linux screen (with and without the SkSL bundle) and the 940×600 minimum window.
Windows is `PerMonitorV2`, so also drag the window between monitors with
different scale factors.

### Collecting frame data

Run profile/release builds with `--dart-define=XENTERM_FRAME_STATS=true`. Every
60 frames one `FRAMESTATS` line reports build/raster/total percentiles, the
per-frame `over16`/`over32` counters, and `mode`, `dpr` and `refresh` — check the
last three match before comparing two runs. Debug-build numbers mean nothing.