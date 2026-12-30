<p align="center">
  <img src="docs/images/app-icon.png" width="96" height="96" alt="Performance Status 应用图标">
</p>

<h1 align="center">Performance Status</h1>

<p align="center">
  在 Mac 菜单栏查看 CPU、内存、磁盘和网络，打开主窗口回看最近 60 秒的变化。
</p>

<p align="center">
  <a href="https://rallyivelt-eng.github.io/performance-status/">官方网站</a> ·
  <a href="#快速开始">快速开始</a> ·
  <a href="#选择外观与背景">外观与背景</a> ·
  <a href="#定制菜单栏">定制菜单栏</a> ·
  <a href="#常用操作">常用操作</a> ·
  <a href="#读懂数据">读懂数据</a> ·
  <a href="docs/testing.md">开发与测试</a>
</p>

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

Performance Status 使用 SwiftUI 和 AppKit 构建。主窗口和菜单栏共用本机采样数据，常用指标约每秒更新一次。无需登录、联网或管理员权限。主题和显示偏好保存在当前 Mac，性能历史仅保留在内存中。

## 快速开始

### 下载安装

[下载 1.1 免费预览版（DMG）](https://github.com/rallyivelt-eng/performance-status/releases/download/v1.1-preview/PerformanceStatus-1.1-Preview-arm64.dmg) · [版本说明与 SHA-256](https://github.com/rallyivelt-eng/performance-status/releases/tag/v1.1-preview)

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

按 `⌘,` 打开「显示设置」。选「随主题」时，背景和卡片会随主窗口主题变色。也可以固定为素色、薄荷、晴空、紫雾、暖杏、蔷薇或青竹，再单独选择图标与曲线配色。设置窗口和菜单栏弹窗同步切换，顶部透明读数仍按系统菜单栏的明暗显示。重启后保留选择。

## 定制菜单栏

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/status-dark.png">
    <img src="docs/images/status-light.png" width="360" alt="透明菜单栏上的 CPU 折线、内存占比环、磁盘读写条和网络双向线">
  </picture>
</p>

1. 点击菜单栏的实时读数，在 **「菜单栏显示」** 里勾选一到四项。想节省空间，可以只选 CPU 和内存，两项会在同一列上下排列。
2. 默认只显示图标和文字。在 **「显示统计图」** 里勾选某一项，图表就会替换它的图标，数值仍然保留。悬停可查看图表说明。
3. 按 `⌘,` 打开 **「显示设置」**，从极光、冰川、星云、日落、樱霞、青林中选择。菜单栏可以单独配色，点「跟随主窗」可恢复联动。
4. 在 **「显示项目」** 里开启交换空间、电池与供电或 CPU 占用前五的进程。隐藏某个模块也会隐藏它的菜单栏读数，重新开启后会恢复原来的选择。

| 菜单栏详情与图表开关 | 主题与显示设置 |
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

## 读懂数据

| 指标 | 菜单栏图表 | 怎么看 |
| --- | --- | --- |
| CPU | 折线 | 最近 60 秒的全机使用率。所有逻辑核心合计为 100%。 |
| 内存 | 占比环 | 显示估算的内存使用率。计算时扣除空闲页和非活跃页，结果可能与「活动监视器」不同。 |
| 磁盘 | 读写条 | 上读下写。以当前较快的方向为满长，比较两者速度。实际吞吐量看旁边的数值。 |
| 网络 | 双向线 | 上收下发。两条线共用同一速率刻度，展示最近 60 秒活动物理网口的流量。 |

**磁盘空间和读写速度的统计范围不同。** 已用与可用空间来自启动数据卷所在的 APFS 共享容器，可用空间不含可清除空间。读写速度统计承载启动盘的整块物理设备，包括其他卷和后台活动。

**进程 CPU 占用可以超过 100%。** 进程榜按单个逻辑核心为 100% 计量。一个进程同时占用多个核心时，数值可能高于 100%。

**各项指标的刷新频率不同。** 磁盘容量约每 5 秒刷新，进程榜约每 2 秒刷新，交换空间和供电信息约每 10 秒刷新。切换网络或从睡眠中唤醒后，速率会重新采样。缺失的读数不会当成零，趋势线会在缺口处断开。

## 更新与开发

在仓库目录内运行 `git pull --ff-only` 获取更新。先用 `⌘Q` 完全退出旧版，再运行 `./build-local.sh`，重新打开生成的应用。

[开发与测试指南](docs/testing.md) 包含构建方式、核心单元测试、真实数据验证、界面截图和异常场景复测方法。
