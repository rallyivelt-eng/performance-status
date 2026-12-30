# Performance Status

macOS 原生本机性能监控。主窗与菜单栏共用一次约 1 Hz 采样。默认启动使用本机真实数据，应用无需管理员权限或网络连接。

## 构建与打开

在本目录运行以下命令。需要本机 Xcode 工具链和 macOS SDK，已验证环境为 macOS 27.3 arm64、Xcode 27.0。

```sh
./build-local.sh
open build/Release/PerformanceStatus.app
```

脚本从源文件编译采集静态模块和原生应用，生成应用图标，并对本地应用做临时签名验证。可用 `./build-local.sh /本地/输出目录` 指定产物位置，适合独立副本验证。

工程保留共享 `PerformanceStatus` 与 `PerformanceStatusCore` scheme。当前 Mac 的 `xcodebuild` 加载 `IDESimulatorFoundation` 时因缺少 `CoreSimulator.framework` 退出，scheme 已静态核对。上述脚本是本机已运行的构建路径。

## 主题颜色

- 点主窗口顶部的主题名称或按 `⌘,` 打开「显示设置」。主窗口和菜单栏各有极光、冰川、星云、日落、樱霞、青林六种配色。主窗口和详情面板跟随 macOS 切换浅深色。
- 菜单栏默认跟随主窗口。点顶部实时读数，在弹窗「菜单栏主题」中直接选色即可单独配色，点「跟随主窗」恢复联动。主题立即生效，重启后保留，不改变指标选择或刷新间隔。
- 顶部菜单栏为透明背景，默认只显示小图标与文字。图标及统计图使用所选主题色，数字随菜单栏深浅调整。可通过 `./ClientTests/run-local.py --mode themes` 在隔离偏好中验证。

## 菜单栏统计图

点击顶部实时读数，或按 `⌘,` 进入显示设置。先选指标，再勾选下方对应的「显示统计图」选项。图表会替换该指标的小图标，数值保留。也可以一键开启或关闭当前所选指标的图表。开关保存在本机，隐藏指标时保留选择。图表只影响顶部菜单栏。

| 指标 | 图表 | 读法 |
|---|---|---|
| CPU | 折线 | 最近 60 秒的全机使用率，纵轴为 0–100% |
| 内存 | 占比环 | 当前估算占用占物理内存的比例 |
| 磁盘 | 读写条 | 上读下写，用较快方向作为满长比较当前读写速度，缺一方向时显示图标 |
| 网络 | 双向线 | 最近 60 秒上收下发，共用速率刻度 |

缺少有效读数时回到图标和状态文字。悬停可查看图表说明。用 `./ClientTests/run-local.py --mode charts` 可独立验证图表偏好和异常状态。

## 窗口与读数

- 黄色最小化、关闭窗口、⌘M、⌘W 或窗内「退出」均收起窗口。提示保留三秒，采样继续。菜单栏「打开主窗口」、Dock 或再次打开应用可恢复同一窗口。
- 点菜单栏读数，在「菜单栏显示」中分别勾选 CPU、内存、磁盘、网络，也可以在「显示设置」中调整。收起主窗后仍会刷新所选读数。CPU 和内存同时勾选时上下排列，共用一列。磁盘读写、网络收发各分两行。悬停可查看完整读数。再次点击可取消，至少保留一项。首次使用默认显示 CPU 和内存。旧版已选指标会保留，并搭配 CPU（原选 CPU 则搭配内存）。此后按本机保存的组合恢复。暂时隐藏模块会隐藏相应缩略内容，全部隐藏时保留设置入口。详情中的「完全退出」、应用菜单或 ⌘Q 可结束进程。
- CPU 为所有逻辑核归一后的占用百分比，精度受实际累计 tick 量化粒度约束。内存为物理总量减去空闲和 inactive 页所占字节的估算，单位 GiB。
- 磁盘容量属于启动数据卷所在 APFS 共享容器，显示已用与未分配空间，容量约每 5 秒尝试刷新，满 10 秒失效。物理整盘读写单独列出。
- 速度是相邻有效采样之间的平均值，有效间隔为大于 0 且不超过 3 秒，使用十进制速率单位。网络只统计活动的物理网口，每轮重新识别。新网卡加入后的首个样本建立基线，下一次采样开始显示合计收发速度。
- 在主窗口、菜单栏详情或按 ⌘, 可打开显示设置。七项内容可以分别隐藏，偏好保存在当前 Mac。全部隐藏后仍可从菜单栏重新打开设置。
- 交换空间显示系统当前已用与分配总量（GiB）；电池显示电量、充电状态及实际供电来源。CPU 排行显示此用户可读取的前五个进程，按连续两次观测的 CPU 时间差排序，单个逻辑核为 100%。新增项目按显示需要采集；进程榜约每 2 秒更新，交换空间与电源约每 10 秒更新。
- 界面跟随系统外观、降低透明度和提高对比度。读数及趋势使用直接更新，减少动态效果时也无需播放过渡。趋势保留 60 秒以内的有效样本，错误或缺样处断开。

## 开发侧验证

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
- 测试主题和尺寸命令为 `light`、`dark`、`system`、`minimum`、`default`。主题仅作用于候选进程。窗口位置和编号可用 `inspect` 获取。
- `settings` / `close-settings` 打开或关闭显示设置；`hide-<id>` / `show-<id>` 对应 `cpu`、`memory`、`disk`、`network`、`swap`、`battery`、`processes`。显式 QA 模式下，`inspect-extras` 只输出额外指标状态和匿名 CPU 数值；`capture-status` 可将已呈现的应用原生控件导出到宿主指定的 `PS_QA_CAPTURE_DIRECTORY`。
- 生命周期命令为 `minimize`、`close`、`hide`、`restore`、`reopen`、`menu`、`dismiss-menu`、`quit`、`sleep`、`wake`。可用 `conceal-status`、`reveal-status`、`fail-register`、`allow-register`、`fail-receipt`、`allow-receipt` 注入呈现状态。
- `freeze`、`unfreeze` 停止和恢复采样循环推进。冻结时用 `boundary-3s`、`boundary-over-3s`、`boundary-capacity` 注入投影时刻，观察 CPU 源样本恰好 3 秒、超过 1 纳秒及容量样本满 10 秒。正常模式仍使用独立计时器。
- `capacity-hang`、`capacity-timeout`、`capacity-error`、`capacity-normal` 只影响容量源；`capacity-hang` 会占住容量源槽位，释放后返回故意过期的结果。带 `--fixtures` 时另外支持 `values-long`、`values-zero`、`values-mixed`、`values-denied`、`disk-read-error`、`links-empty`、`links-change`。
