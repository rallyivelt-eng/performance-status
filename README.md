<p align="center">
  <img src="docs/images/app-icon.png" width="96" height="96" alt="Performance Status 应用图标">
</p>

<h1 align="center">Performance Status</h1>

<p align="center">
  在 macOS 和 Windows 上查看 CPU、内存、磁盘与网络，回看最近 60 秒的变化。
</p>

<p align="center">
  <a href="https://rallyivelt-eng.github.io/performance-status/">官方网站</a> ·
  <a href="#下载">下载</a> ·
  <a href="#windows-开发预览版">Windows</a> ·
  <a href="#快速开始">macOS</a> ·
  <a href="#选择外观与背景">外观与背景</a> ·
  <a href="#定制菜单栏">定制菜单栏</a> ·
  <a href="#常用操作">常用操作</a> ·
  <a href="#读懂数据">读懂数据</a> ·
  <a href="docs/testing.md">开发与测试</a>
</p>

## 下载

| 平台 | 版本 | 安装文件 | 校验与说明 |
| --- | --- | --- | --- |
| Windows 11 x64 | 0.1.0 开发预览版，未签名 | [安装版 EXE](https://github.com/rallyivelt-eng/performance-status/releases/download/windows-v0.1.0-preview/PerformanceStatus-0.1.0-Windows-x64-Setup.exe) · [便携版 ZIP](https://github.com/rallyivelt-eng/performance-status/releases/download/windows-v0.1.0-preview/PerformanceStatus-0.1.0-Windows-x64-Portable.zip) | [SHA-256](https://github.com/rallyivelt-eng/performance-status/releases/download/windows-v0.1.0-preview/SHA256SUMS.txt) · [版本说明](https://github.com/rallyivelt-eng/performance-status/releases/tag/windows-v0.1.0-preview) |
| macOS 14+ · Apple Silicon | 1.2 免费预览版，未公证 | [磁盘镜像 DMG](https://github.com/rallyivelt-eng/performance-status/releases/download/v1.2-preview/PerformanceStatus-1.2-Preview-arm64.dmg) | [校验与说明](https://github.com/rallyivelt-eng/performance-status/releases/tag/v1.2-preview) |

## Windows 开发预览版

Windows 11 x64 用户可以使用当前用户安装包，或完整解压 ZIP 后运行 `PerformanceStatus.exe`。在「显示设置」中选择 1 到 6 项读数，点「固定读数」开启常驻浮条。单击托盘图标恢复主窗口，右击可完全退出。

安装包和程序均未签名。请先核对 SHA-256，遇到安全警告时不要关闭系统防护。已在 [GitHub 托管的 Windows Server 2025 环境](https://github.com/rallyivelt-eng/performance-status/actions/runs/52944194687)验证下载安装、采样、启动、单实例和卸载。Windows 11 实体机、多屏缩放、真实睡醒及长期资源占用仍需测试。

[Windows 源码与构建指南](https://github.com/rallyivelt-eng/performance-status/tree/feature/windows-client/desktop) · [Windows 官网入口](https://rallyivelt-eng.github.io/performance-status/#windows) · [显示设置示例](docs/images/windows/settings.png)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/windows/night.png">
    <img src="docs/images/windows/main.png" width="900" alt="Windows 版主窗口预览，采用示例数据">
  </picture>
</p>

## macOS 预览版

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/dashboard-dark.png">
    <img src="docs/images/dashboard-light.png" width="900" alt="主窗口显示 CPU 与内存趋势、磁盘已用和可用空间、读写速度及网络收发速度">
  </picture>
</p>

<p align="center">
  <a href="docs/images/dashboard-light.png">浅色主窗口</a> ·
  <a href="docs/images/dashboard-dark.png">深色主窗口</a>
</p>

macOS 版使用 SwiftUI 和 AppKit 构建。主窗口和菜单栏共用本机采样数据，常用指标约每秒更新一次。无需登录、联网或管理员权限。主题和显示偏好保存在当前 Mac，性能历史仅保留在内存中。

## 快速开始

### 下载安装

[下载 1.2 免费预览版（DMG）](https://github.com/rallyivelt-eng/performance-status/releases/download/v1.2-preview/PerformanceStatus-1.2-Preview-arm64.dmg) · [版本说明与 SHA-256](https://github.com/rallyivelt-eng/performance-status/releases/tag/v1.2-preview)

安装包面向 Apple Silicon Mac，最低部署目标为 macOS 14.0。请打开 DMG，将 PerformanceStatus 拖入 Applications，推出镜像后从「应用程序」启动。更新前先按 `⌘Q` 退出旧版。

> **预览版未经 Apple 公证。** 应用仅有本地临时签名，未通过 Gatekeeper 默认检查，浏览器下载后可能被拦截。请核对来源和文件校验值，确认信任后再参阅 [Apple 的首次打开说明](https://support.apple.com/zh-cn/102445)。也可以选择在本机构建。

### 从源码构建

准备一台安装了 Xcode 和 macOS SDK 的 Mac，在终端运行以下命令。已验证环境为 Apple Silicon、macOS 27.3、Xcode 27.0。

```sh
git clone https://github.com/rallyivelt-eng/performance-status.git
cd performance-status
./build-local.sh
open build/Release/PerformanceStatus.app
```

第一次打开时，菜单栏默认显示 **CPU 和内存**。速率需要连续两次采样，刚启动时显示「采样中」是正常现象。以后可以直接在 Finder 中双击 `build/Release/PerformanceStatus.app`。

## 选择外观与背景

从 1.1 起，可以单独设置应用外观。点击主窗口右上角的半圆、太阳或月亮，即可选择「跟随系统」「浅色」或「深色」。应用不会修改 macOS 的外观设置。

按 `⌘,` 打开「显示设置」并选择「主题与外观」。选「随主题」时，背景和卡片会随主窗口主题变色。也可以固定为素色、薄荷、晴空、紫雾、暖杏、蔷薇或青竹，再单独选择图标与曲线配色。设置窗口和菜单栏弹窗同步切换，顶部透明读数仍按系统菜单栏的明暗显示。重启后保留选择。

## 定制菜单栏

### 避免读数被系统收起

1.2 新增「菜单栏与浮条」设置。macOS 27 在菜单栏空间不足时会把项目放进双箭头内。可按住 `⌘` 拖动读数调整原生菜单栏顺序，实际可见范围由系统决定。若切换应用后仍容易被收起，可在主窗口点击「固定读数」，或按 `⌘,` 打开「菜单栏与浮条」。

- **常驻浮条** 在桌面置顶显示读数，顶部菜单栏只保留入口图标。拖动浮条左侧手柄可定位，右侧箭头用于手动收起和展开。点击读数查看详情。
- **菜单栏** 使用透明的系统菜单栏，**两处显示** 同时保留两种视图，**仅图标** 手动收起所有读数。
- **读数样式** 支持紧凑双行、清晰单行、自由排列、三档字号、主题色或单色图标及纯文字。图标可放在数字左侧或右侧。纯文字模式暂时隐藏已选图表。
- **显示位置** 支持四角预设与拖动定位。应用会记住设置和折叠状态，点「恢复默认」可还原位置和样式。

### 自由排列读数

<p align="center">
  <img src="docs/images/tiles.png" width="455" alt="常驻浮条分两行显示 CPU、内存、磁盘读写、网络收发">
</p>

点菜单栏读数选择「自由排列」，或按 `⌘,` 打开「菜单栏与浮条」→「读数样式」→「自由排列」。CPU、内存、磁盘读取、磁盘写入、网络接收、网络发送可独立选择。点格子可更换或移除读数，选择已在显示的读数会交换两格位置。也可以直接拖动交换。

| 想要的排法 | 显示个数 | 每行列数 |
| --- | --- | --- |
| 只显示网络发送 | 1 | 自动单列，点格子选「网络发送」 |
| CPU、内存并排 | 2 | 2 |
| 四项排成两行 | 4 | 2 |
| 六项横排 | 6 | 6，空间不足时建议用浮条 |
| 六项竖排 | 6 | 在「常驻浮条」选择 1 |

系统菜单栏最多两行，浮条最多六行。「两处显示」时共用读数和顺序，菜单栏会按两行上限调整列数。布局、顺序和个数保存在当前 Mac。切换回紧凑双行或清晰单行会使用之前的分组选择。自由排列中的磁盘和网络图表分别显示单个方向的 60 秒趋势。

### 选择指标与统计图

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/status-dark.png">
    <img src="docs/images/status-light.png" width="360" alt="透明菜单栏上的 CPU 折线、内存占比环、磁盘读写条和网络双向线">
  </picture>
</p>

1. 在紧凑双行或清晰单行布局下，点击菜单栏的实时读数，在 **「菜单栏显示」** 里勾选一到四项。想节省空间，可以只选 CPU 和内存，两项会在同一列上下排列。
2. 默认只显示图标和文字。在 **「显示统计图」** 里勾选某一项，图表就会替换它的图标，数值仍然保留。悬停可查看图表说明。
3. 按 `⌘,` 打开 **「显示设置」**，从极光、冰川、星云、日落、樱霞、青林中选择。菜单栏可以单独配色，点「跟随主窗」可恢复联动。
4. 在 **「显示项目」** 里开启交换空间、电池与供电或 CPU 占用前五的进程。隐藏某个模块也会隐藏它的菜单栏读数，重新开启后会恢复原来的选择。

| 菜单栏详情与图表开关 | 自由排列与后台节能 |
| :---: | :---: |
| <img src="docs/images/menu.png" width="306" alt="在菜单栏弹窗中勾选指标并开启统计图"> | <img src="docs/images/settings.png" width="350" alt="在显示设置中选择主窗口主题、菜单栏配色和显示项目"> |

## 常用操作

| 想要做什么 | 操作 |
| --- | --- |
| 收起窗口并继续监控 | 点黄色最小化、红色关闭、窗口内「退出」，或按 `⌘M`、`⌘W` |
| 恢复主窗口 | 点击菜单栏读数 →「打开主窗口」，也可以点 Dock 图标或在应用内按 `⌘1` |
| 调整显示设置 | 点击齿轮或按 `⌘,` |
| 停止采样并退出应用 | 选择「完全退出」或按 `⌘Q` |

> **窗口内的「退出」只会收起主窗口。** 如果菜单栏空间不足，看不到读数，可以从 Dock 或 Finder 重新打开应用，再减少勾选的指标。

1.2 会在主窗口收起或被完全遮挡、详情关闭时，暂停主面板重绘、进程排行、交换空间、电池和磁盘容量查询。CPU、内存、磁盘读写和网络仍约每秒采样一次。在「菜单栏与浮条」打开「后台节能」，可以让后台读数约每 2 秒显示一次，采样频率不变。打开详情或重新显示主窗口会立即恢复每秒刷新。只需保留历史时，可将浮条折叠或选择「仅图标」，进一步减少绘制开销。

## 读懂数据

| 指标 | 菜单栏图表 | 怎么看 |
| --- | --- | --- |
| CPU | 折线 | 最近 60 秒的全机使用率。所有逻辑核心合计为 100%。 |
| 内存 | 占比环 | 显示估算的内存使用率。计算时扣除空闲页和非活跃页，结果可能与「活动监视器」不同。 |
| 磁盘 | 读写条 | 上读下写。以当前较快的方向为满长，比较两者速度。实际吞吐量看旁边的数值。 |
| 网络 | 双向线 | 上收下发。两条线共用同一速率刻度，展示最近 60 秒活动物理网口的流量。 |

**磁盘空间和读写速度的统计范围不同。** 已用与可用空间来自启动数据卷所在的 APFS 共享容器，可用空间不含可清除空间。读写速度统计承载启动盘的整块物理设备，包括其他卷和后台活动。

**进程 CPU 占用可以超过 100%。** 进程榜按单个逻辑核心为 100% 计量。一个进程同时占用多个核心时，数值可能高于 100%。

**各项指标的刷新频率不同。** 主窗口或菜单详情显示磁盘容量时约每 5 秒刷新一次。仅显示顶部读数时暂停容量查询，重新打开后按需刷新，磁盘读写速度仍按秒采样。进程榜约每 2 秒刷新，交换空间和供电信息约每 10 秒刷新。切换网络或从睡眠中唤醒后，速率会重新采样。缺失的读数不会当成零，趋势线会在缺口处断开。

## macOS 更新与开发

在仓库目录内运行 `git pull --ff-only` 获取更新。先用 `⌘Q` 完全退出旧版，再运行 `./build-local.sh`，重新打开生成的应用。

[开发与测试指南](docs/testing.md) 包含构建方式、核心单元测试、真实数据验证、界面截图和异常场景复测方法。
