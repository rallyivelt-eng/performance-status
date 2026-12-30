# 开发与测试

[返回首页](../README.md)

在仓库根目录执行以下命令。核心测试使用 macOS 上的 XCTest，客户端测试需要 Python 3 和图形桌面会话。先运行 `./build-local.sh`，确保测试使用当前代码构建的应用。

## 构建说明

`build-local.sh` 通过 `xcrun` 调用 Clang 和 Swift 编译器，链接本机采集模块与原生界面，生成图标，按可执行文件的部署目标填写最低系统版本，并对应用做本地临时签名。可用 `./build-local.sh /path/to/output` 指定独立输出目录。用 `--app /path/to/output/PerformanceStatus.app` 指定客户端测试的应用。

仓库提供 `PerformanceStatus` 和 `PerformanceStatusCore` 两个共享 Xcode scheme。开发机的 `xcodebuild` 曾在加载 `IDESimulatorFoundation` 时因缺少 `CoreSimulator.framework` 退出。两个 scheme 仅做过静态检查，已实测的本机构建方式为命令行脚本。

## 运行测试

```sh
./CoreTests/run-local.sh
./ClientTests/run-local.py
```

单独运行 `./ClientTests/run-local.py --mode settings` 可复验七项显示、全隐藏入口、紧凑指标回退和重启恢复。测试使用独立的临时偏好域，不覆盖当前用户的选择。

验证扩展指标的 PID 复用、排序、实际供电/交换空间与关闭采集行为：

```sh
probe_dir="$(mktemp -d)"
swiftc -O -swift-version 6 -parse-as-library App/AdditionalMetrics.swift ClientTests/AdditionalMetricsTests.swift -o "$probe_dir/ResourceProbe"
"$probe_dir/ResourceProbe"
```

客户端测试会打开候选，并检查真实窗口、菜单以及同一应用中的注入分支，以及运行容量子进程期间的退出和回收。需要仅本应用截图时，在具备截取窗口条件的桌面会话运行：

```sh
evidence="$(mktemp -d)"
./ClientTests/run-local.py --captures "$evidence" --evidence "$evidence/observations.jsonl"
```

运行 `./ClientTests/run-local.py --mode multi` 可在独立偏好域验证旧版迁移、多选、最小化刷新、显隐和重启恢复。

### 同候选 QA 管道

`ClientTests/run-local.py` 提供可复用的测试宿主和命令示例。测试宿主通过 `subprocess.Popen` 为应用可执行文件继承匿名 stdin/stdout 管道，再传入 `--qa`。每个输入命令独占一行，输出为 JSONL。独立测试可在宿主侧保存简短记录。默认启动不启用管道、文件记录或注入。格式包括 `attempt`、`busy`、`endpoint`、`publish`、`present`、生命周期和 `usage`。端点硬件身份为会话内临时别名。观察值的 `dropped` 计数非零时应重取缺失证据。

- `--qa` 默认仍采真实系统。额外加 `--fixtures` 后，原生窗口和同一采样器处理明确标记的固定输入。
- `--qa --usage-only` 关闭详细端点与界面记录，保留真实采集及按需 `usage`，用于采样自身和已回收子进程的累计 CPU 秒数及应用 footprint。前台、仅菜单栏及详情状态分别截取两端测量。终止命令为 `quit`。
- `mode-system`、`mode-light` 和 `mode-dark` 控制应用窗口外观。`background-<id>` 设置背景，可用值见 [BackgroundTone](../Views/MonitorTheme.swift)。
- 测试主题和尺寸命令为 `light`、`dark`、`system`、`minimum`、`default`。主题仅作用于候选进程。窗口位置和编号可用 `inspect` 获取。
- `settings` / `close-settings` 打开或关闭显示设置；`hide-<id>` / `show-<id>` 对应 `cpu`、`memory`、`disk`、`network`、`swap`、`battery`、`processes`。显式 QA 模式下，`inspect-extras` 只输出额外指标状态和匿名 CPU 数值；`capture-status` 可将已呈现的应用原生控件导出到宿主指定的 `PS_QA_CAPTURE_DIRECTORY`。
- 生命周期命令为 `minimize`、`close`、`hide`、`restore`、`reopen`、`menu`、`dismiss-menu`、`quit`、`sleep`、`wake`。可用 `conceal-status`、`reveal-status`、`fail-register`、`allow-register`、`fail-receipt`、`allow-receipt` 注入呈现状态。
- `freeze`、`unfreeze` 停止和恢复采样循环推进。冻结时用 `boundary-3s`、`boundary-over-3s`、`boundary-capacity` 注入投影时刻，观察 CPU 源样本恰好 3 秒、超过 1 纳秒及容量样本满 10 秒。正常模式仍使用独立计时器。
- `capacity-hang`、`capacity-timeout`、`capacity-error`、`capacity-normal` 只影响容量源；`capacity-hang` 会占住容量源槽位，释放后返回故意过期的结果。带 `--fixtures` 时另外支持 `values-long`、`values-zero`、`values-mixed`、`values-denied`、`disk-read-error`、`links-empty`、`links-change`。
- `metric-<id>` 增减菜单栏指标，`chart-<id>` 切换对应图表。这里的 ID 为 `cpu`、`memory`、`disk`、`network`。`charts-on` 和 `charts-off` 只影响当前选中的指标。
- `palette-<id>` 切换主窗口配色，`palette-menu-<id>` 切换独立菜单栏配色，`palette-follow` 恢复跟随。可用的主题 ID 见 [MonitorTheme.swift](../Views/MonitorTheme.swift)。

## 按功能复测

| 命令 | 检查内容 |
| --- | --- |
| `./ClientTests/run-local.py --mode charts` | 默认无图、逐项开关、断网、零读写、重启后保留选择 |
| `./ClientTests/run-local.py --mode appearance` | 明暗外观、背景与主题分离、设置和弹窗同步及重启恢复 |
| `./ClientTests/run-local.py --mode themes` | 六套主题、独立配色与恢复跟随 |
| `./ClientTests/run-local.py --mode fixtures` | 注入长数值、故障、睡眠与唤醒事件 |
| `./ClientTests/run-local.py --mode real` | 使用本机读数，检查窗口收起与菜单栏刷新 |
| `./ClientTests/run-local.py --mode child` | 磁盘容量查询期间退出并回收子进程 |

`./CoreTests/run-local.sh --budget` 可运行采集模块的短时开销测试。它不包含界面开销。测量完整应用时，请分别记录前台和仅菜单栏状态，并将应用自身与已回收的子进程 CPU 用时相加。

截图前可隐藏进程排行。公开测试记录或图片前，请检查应用名称、用户名、文件路径和设备信息。

## 打包预览版

在仓库根目录运行 `./scripts/package-preview.sh`。脚本指定 `arm64-apple-macosx14.0` 目标，生成带 Applications 快捷方式的只读 DMG 和 SHA-256 校验文件，默认输出到 `build/distribution/`。重复构建请传入新目录。脚本使用临时签名，未接入 Developer ID 或 Apple 公证，也不会自动发布。

官网由 GitHub Pages 从 `main` 分支的 `docs/` 目录发布。安装文件位于 GitHub Releases。更新版本时须同步官网和 README 中的下载地址、系统要求、文件大小、校验值及签名状态。
