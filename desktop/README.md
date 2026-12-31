# Performance Status for Windows

Windows 11 x64 开发预览 0.1.0。当前目录是独立的 Rust 工作区。已有 Mac 应用、Xcode 工程、DMG 脚本和网站均无需此工具链。

**验证状态**　已从 Apple Silicon 主机交叉编译 Windows x64 发行程序，并生成当前用户安装包及便携 ZIP。已在 [Windows Server 2025 托管环境](https://github.com/rallyivelt-eng/performance-status/actions/runs/52944194687)从公开链接下载两种包并验证校验值、15 秒采样、当前用户安装、主窗口启动、重复启动及卸载。托盘交互、Windows 11 实体机、多屏 DPI、睡眠唤醒与长期功耗仍待验证。安装包与程序未签名，仅供预览测试。

[下载安装版](https://github.com/rallyivelt-eng/performance-status/releases/download/windows-v0.1.0-preview/PerformanceStatus-0.1.0-Windows-x64-Setup.exe) · [下载便携版](https://github.com/rallyivelt-eng/performance-status/releases/download/windows-v0.1.0-preview/PerformanceStatus-0.1.0-Windows-x64-Portable.zip) · [版本说明与校验文件](https://github.com/rallyivelt-eng/performance-status/releases/tag/windows-v0.1.0-preview)

## 运行

- 便携版请完整解压 `PerformanceStatus-0.1.0-Windows-x64-Portable.zip`，打开目录内的 `PerformanceStatus.exe`。
- 安装版使用 `PerformanceStatus-0.1.0-Windows-x64-Setup.exe`，默认安装在 `%LOCALAPPDATA%\Programs\PerformanceStatus`。安装器写入当前用户的开始菜单与卸载项，更新或卸载前请完全退出。无须管理员权限。
- 先用 PowerShell 的 `Get-FileHash -Algorithm SHA256` 核对文件和 `SHA256SUMS.txt`。若 Windows 阻止运行，不要降低系统安全策略。

### 操作

| 操作 | 行为 |
| --- | --- |
| 主窗口 | 四张卡片显示全机 CPU、物理内存、系统卷容量与所在整盘读写、活动物理网络收发。曲线回看最近 60 秒。 |
| 收至托盘或关闭 | 首次说明后台行为。左击托盘或再次运行恢复唯一主窗。用户可右击切换浮条、打开设置、关于或完全退出。托盘注册失败时保留主窗。 |
| 固定读数 | 打开置顶浮条，左侧手柄拖动，右侧箭头折叠。点击数字恢复主窗。显示器变化时重新限制到工作区。 |
| 显示设置 | 选择 1–6 个独立读数和列数，每行 1 列即可竖排。点选两个位置格或拖动交换顺序。设置页按三列编辑，浮条按所选列数显示。支持三档字号、六种强调色、明暗跟随系统和趋势开关。 |
| 后台节能 | 默认开启。稳定状态浮条约 2 秒显示一次，采样仍为约 1 Hz。主窗隐藏且浮条折叠或未启用时不生成趋势图，托盘保留静态提示。 |

只将偏好写入 `%LOCALAPPDATA%\PerformanceStatus\settings.json`，卸载保留偏好。退出后历史清空。未知配置版本或损坏文件不覆盖，改用默认值。诊断模式需显式启动。日常采集不需要联网。

## 工程结构

| 路径 | 说明 |
| --- | --- |
| `crates/metrics-core` | CPU 增量、逐接口流量、过期时间、历史、单位、布局约束和节能规则 |
| `crates/windows-source` | Win32 采集、PDH 通配路径本地化、卷映射、分源工作线程与单一调度器 |
| `crates/desktop-ui` | Slint 主面板、设置、关于、曲线和浮条。示例数据仅在独立的 preview 示例程序中 |
| `apps/windows` | Windows 进程入口、原生托盘、系统消息、单实例恢复、窗口位置与设置保存 |
| `scripts` | 本地自检、CPU 和内存测量、依赖声明、NSIS 安装器和便携包生成 |

Windows 采用隐藏顶层窗口接收 Explorer 重建、显示器与电源消息。用 Shell_NotifyIconW 管理图标，避免两套托盘同时注册。单实例由会话内互斥量与只接受恢复请求的窗口消息实现。当前左击直接打开主窗口，没有第二套独立的托盘详情窗口。

### 指标口径与降级

- CPU 用 GetSystemTimes，内核时间包含空闲。多处理器组机器暂报不可用。内存按 GlobalMemoryStatusEx 总量减可用量估算。
- 系统卷根据 Windows 目录解析。GetDiskFreeSpaceExW 取当前用户总量与可用量，磁盘空间按十进制 GB/TB，内存按 GiB。
- 读取卷区段，去重后必须唯一匹配磁盘编号和 PDH 实例。PDH 已返回每秒速率，不再差分。不支持的总线类型、非唯一映射或访问失败时不以全盘总和代替。容量与吞吐独立。
- 物理网卡按接口标识汇总收发，集合变化重建基线。空链路和成功读到零流量分开处理。每源只保留一个执行中的任务，快源 700 ms、容量 2 s 超时，快指标超过 3 s、容量达到 10 s 即过期。UI 下次刷新时反映状态。
- 软件渲染器是当前基线。系统遮挡判断仅覆盖可明确判断的最大化前景窗口，其他情况继续刷新。进程排行、分页文件、电池与供电暂不在首版范围。

## 构建与测试

Windows 建议使用带 Windows SDK 的 Visual Studio x64 Native Tools 终端，并安装 rustup、Python 3.10+ 和 NSIS 3。确保 `rc.exe`、`link.exe`、`makensis` 在 PATH 中。以下命令在 `desktop` 目录运行。原生 MSVC 路径尚待 Windows 验证。

```powershell
cargo fmt --all --check
cargo test --locked --workspace
cargo clippy --locked --workspace --all-targets --no-deps -- -D warnings
cargo build --locked --release --target x86_64-pc-windows-msvc -p performance-status
python scripts/package.py --target x86_64-pc-windows-msvc
```

本次使用 Rust 1.101.0、Slint 1.19.1、LLVM-MinGW 20261215 UCRT 和 NSIS 3.13 交叉构建。在装有相同工具的主机上，把 LLVM-MinGW 的 bin 目录加入 PATH，并确保能找到 NSIS 和 Python 3。

```sh
rustup target add x86_64-pc-windows-gnullvm
export CARGO_TARGET_X86_64_PC_WINDOWS_GNULLVM_LINKER=x86_64-w64-mingw32-clang
export CC_x86_64_pc_windows_gnullvm=x86_64-w64-mingw32-clang
export AR_x86_64_pc_windows_gnullvm=llvm-ar
python3 scripts/package.py --target x86_64-pc-windows-gnullvm
```

输出位于 `dist/`，不加入版本控制。NSIS 引导器为 32 位，实际应用为 64 位。发布包附带依赖声明，程序的「关于」页使用 Slint 提供的 AboutSlint 组件。公开分发前仍须完成许可复核、签名和真机验收。

仅验证界面可运行 `cargo run --locked -p desktop-ui --example preview`。在有图形会话的测试目录运行，输出 main、night、settings、strip、about 五张 PPM 截图。该示例使用固定输入，不读取系统真实数据，也不属于 Mac 产品。

## Windows 实机验收

1. 普通用户、单块物理磁盘的 Windows 11 x64 电脑，启动便携程序。运行 `./scripts/check-windows.ps1`，或用 `-Exe` 指定程序路径。脚本调用独立进程的 `--probe` 模式，在临时目录创建 15 行匿名 JSONL。失败时核对磁盘映射及系统计数器，不要提权掩盖问题。
2. 分别在中英文 Windows 下对照同一时间区间的系统计数器。检查网络切换、无链路、容量拒绝、跨盘卷、真实睡醒后不出现速率尖峰。断开一个屏幕，检查浮条仍能操作。覆盖 100%、150%、200% 缩放。
3. 重复收起及恢复 10 次，含快速双击、重新启动程序和 Explorer 重启，确认仅有一个主窗口。完全退出后 2 秒内无进程和图标，继续观察 10 秒。
4. 每种状态先手动切换，再运行 `./scripts/measure-windows.ps1 -ProcessId 1234 -Mode tray`，用实际 PID 替换 1234。模式标签可选 window、strip、tray、economy。脚本只读取该进程的累计 CPU 时间和私有提交内存，不代为切换窗口。预热 65 秒，测量 300 秒。每档重测 3 次，另做 30 分钟驻留，出现子进程时须补充其开销。
5. 分别实测安装、更新、退出、卸载及回退。两台真机达标前，不将此包标记为正式发布版。当前尚未进行第二种渲染器的 Windows 性能对照。
