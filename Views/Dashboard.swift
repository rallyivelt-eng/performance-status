import AppKit
import SwiftUI
import PerformanceStatusCore

enum MonitorInk {
    static let muted = AccentPair(0x495965, 0xB7C4D3).color
}

struct MetricEmblem: View {
    var symbol: String
    var color: Color
    var size: CGFloat = 25

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.54, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.30, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct LiveSection<Content: View>: View {
    @ObservedObject var updates: FrameUpdates
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

struct Dashboard: View {
    @ObservedObject var store: DashboardStore
    let additional: AdditionalMetrics
    var hide: () -> Void
    var quit: () -> Void
    var settings: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    private var palette: MonitorPalette { store.theme.palette }
    private var frame: DisplayFrame? { store.frame }

    var body: some View {
        GeometryReader { bounds in
            if store.canDrawDashboard {
                let compact = bounds.size.height < 655
                ScrollView {
                    VStack(alignment: .leading, spacing: compact ? 12 : 16) {
                        header(narrow: bounds.size.width < 835)
                        if store.visibleModules.contains(.cpu) || store.visibleModules.contains(.memory) {
                            HStack(alignment: .top, spacing: 14) {
                                if store.visibleModules.contains(.cpu) { compute(memory: false, compact: compact) }
                                if store.visibleModules.contains(.memory) { compute(memory: true, compact: compact) }
                            }
                        }
                        if store.visibleModules.contains(.disk) {
                            card {
                                VStack(alignment: .leading, spacing: compact ? 12 : 16) {
                                    heading("磁盘", symbol: "internaldrive", color: palette.disk.color)
                                    HStack(alignment: .top, spacing: 18) {
                                        capacity.frame(maxWidth: .infinity, alignment: .leading)
                                        Divider()
                                        diskActivity.frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                        }
                        if store.visibleModules.contains(.network) { network }
                        if store.visibleModules.contains(.swap) || store.visibleModules.contains(.battery) {
                            HStack(alignment: .top, spacing: 14) {
                                if store.visibleModules.contains(.swap) {
                                    card { ExtraPanel(module: .swap, metrics: additional, palette: palette) }
                                }
                                if store.visibleModules.contains(.battery) {
                                    card { ExtraPanel(module: .battery, metrics: additional, palette: palette) }
                                }
                            }
                        }
                        if store.visibleModules.contains(.processes) {
                            card { ExtraPanel(module: .processes, metrics: additional, palette: palette) }
                        }
                        if store.visibleModules.isEmpty {
                            card {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("尚未选择显示项目").font(.headline)
                                    Button("选择显示项目", action: settings)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, compact ? 20 : 24)
                    .padding(.vertical, compact ? 15 : 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .tint(palette.primary.color)
        .background {
            let colors = store.windowColors
            if opaque || contrast == .increased {
                colors.canvas.color
            } else {
                Rectangle().fill(.regularMaterial)
                    .overlay(colors.canvas.color.opacity(0.94))
                    .overlay(LinearGradient(colors: [.clear, colors.card.color.opacity(0.53), .clear],
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
    }

    private func header(narrow: Bool) -> some View {
        HStack(spacing: 12) {
            MetricEmblem(symbol: "waveform.path.ecg", color: palette.primary.color, size: 41)
            VStack(alignment: .leading, spacing: 3) {
                Text("本机性能").font(.system(size: 25, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    LiveSection(updates: store.dashboardUpdates) {
                        Text(frame.map { "更新于 " + timeOfDay($0.published.wall) } ?? "采样中")
                    }
                    if !narrow {
                        Text("·").accessibilityHidden(true)
                        Text("约 1 秒刷新")
                    }
                }.font(.system(size: 11).monospacedDigit()).foregroundStyle(MonitorInk.muted)
            }
            Spacer(minLength: 5)
            if !store.hideFailed {
                Button { store.togglePin() } label: {
                    Label(store.readoutStyle.location.showsStrip ? "取消固定" : "固定读数",
                          systemImage: store.readoutStyle.location.showsStrip ? "pin.fill" : "pin")
                        .fixedSize()
                }
                .help(store.readoutStyle.location.showsStrip ? "取消浮条，返回菜单栏" : "固定读数为常驻浮条")
                .accessibilityLabel(store.readoutStyle.location.showsStrip ? "取消浮条" : "固定读数")
                WindowModePicker(store: store, compact: true).frame(width: 108)
            }
            Button(action: settings) {
                HStack(spacing: 6) {
                    Circle().fill(LinearGradient(colors: [palette.primary.color, palette.secondary.color],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 12, height: 12)
                    Text(store.theme.name)
                    Image(systemName: "gearshape")
                }
            }
                .help("显示设置（⌘,）").accessibilityLabel("显示设置")
            Text(store.hideFailed ? "未收起，监控仍在窗口运行" : "退出后继续监控")
                .font(.system(size: 12)).foregroundStyle(MonitorInk.muted)
            if store.hideFailed {
                Button("重试", action: hide)
                Button("完全退出", action: quit)
            } else {
                Button(action: hide) { Label("退出", systemImage: "menubar.arrow.up.rectangle") }
                    .accessibilityHint("收起主窗口，监控仍在运行")
            }
        }
    }

    private func compute(memory: Bool, compact: Bool) -> some View {
        let field: Field = memory ? .memoryPct : .cpu
        let name = memory ? "内存占用（估算）" : "CPU"
        let ink = memory ? palette.secondary.color : palette.primary.color
        return card {
            VStack(alignment: .leading, spacing: compact ? 6 : 8) {
                HStack {
                    heading(memory ? "全机内存（估算）" : "全机 CPU", symbol: memory ? "memorychip" : "cpu", color: ink)
                    Spacer()
                    if memory {
                        Explanation(title: "内存估算说明", bodyText: "物理总量减去空闲页和 inactive 页对应的字节数。估算包含部分文件缓存，口径可与活动监视器不同。")
                    }
                }
                LiveSection(updates: store.dashboardUpdates) {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        value(field, label: name, size: compact ? 31 : 35)
                        if memory, frame?.fields[.memoryTotal]?.origin != nil {
                            Text(frame?.fields[.memoryUsed]?.origin == nil ? "总量 " + frame.text(.memoryTotal) :
                                    (frame?.fields[.memoryUsed]?.currentText ?? "") + " / " + frame.text(.memoryTotal))
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle(MonitorInk.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel("已用 " + frame.spoken(.memoryUsed) + "，总量 " + frame.spoken(.memoryTotal))
                        }
                    }
                    Trend(chart: frame?.charts[memory ? .memory : .cpu], anchor: store.projectionTimeNS,
                          primary: memory ? .memory : .cpu, secondary: nil, name: name, directions: "0–100%",
                          colors: (ink, ink), percent: true, readouts: frame.spoken(field))
                        .frame(height: compact ? 39 : 47)
                }
            }
        }
    }

    private var capacity: some View {
        VStack(alignment: .leading, spacing: 10) {
            scope("启动数据卷所在 APFS 共享容器", help: "容器容量说明",
                  explanation: "已用包含同容器其他卷和分配开销。可用为未分配空间，不含可清除空间。配额与保留空间可能限制实际写入。")
            LiveSection(updates: store.dashboardUpdates) {
                pair("容器已用", .capacityUsed, "容器可用", .capacityFree)
                if let totals = store.capacityFraction {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(palette.disk.color.opacity(0.13))
                            Capsule().fill(LinearGradient(colors: [palette.disk.color, palette.primary.color],
                                                           startPoint: .leading, endPoint: .trailing))
                                .frame(width: geometry.size.width * totals)
                        }
                    }.frame(height: 5).accessibilityHidden(true)
                }
                Text(frame.capacityNote).font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(MonitorInk.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var diskActivity: some View {
        VStack(alignment: .leading, spacing: 10) {
            scope("启动盘所在物理整盘", help: "整盘读写说明",
                  explanation: "统计承载启动数据卷的唯一物理整盘，包括后台 I/O。速度为相邻采样之间的平均值。缓存命中可能不产生设备 I/O。")
            LiveSection(updates: store.dashboardUpdates) {
                pair("读取速度", .diskRead, "写入速度", .diskWrite)
                throughputChart(network: false).frame(height: 38)
            }
        }
    }

    private var network: some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    heading("活动物理网络", symbol: "network", color: palette.network.color)
                    Spacer()
                    Explanation(title: "网络统计说明", bodyText: "统计链路活跃的物理 Wi‑Fi 和以太网，排除桥本身、隧道、回环与虚拟接口。VPN 只计底层物理网络。")
                }
                LiveSection(updates: store.dashboardUpdates) {
                    HStack(alignment: .center, spacing: 18) {
                        pair("接收", .netRx, "发送", .netTx).frame(maxWidth: .infinity)
                        Divider()
                        throughputChart(network: true).frame(maxWidth: .infinity).frame(height: 48)
                    }
                }
            }
        }
    }

    private func throughputChart(network: Bool) -> some View {
        Trend(chart: frame?.charts[network ? .network : .disk], anchor: store.projectionTimeNS,
              primary: network ? .netRx : .diskRead, secondary: network ? .netTx : .diskWrite,
              name: network ? "活动物理网络" : "启动盘所在物理整盘",
              directions: network ? "收实线 / 发虚线" : "读实线 / 写虚线",
              colors: (network ? palette.network.color : palette.disk.color, network ? palette.primary.color : palette.secondary.color),
              percent: false, readouts: frame.spoken(network ? .netRx : .diskRead) + "，" + frame.spoken(network ? .netTx : .diskWrite))
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 17).padding(.vertical, 13)
            .background {
                let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
                shape.fill(store.windowColors.card.color)
                shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.55 : 0.10), lineWidth: 1)
            }
    }

    private func heading(_ title: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 8) {
            MetricEmblem(symbol: symbol, color: color)
            Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
        }
    }

    private func scope(_ label: String, help: String, explanation: String) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 13, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 3)
            Explanation(title: help, bodyText: explanation)
        }
    }

    private func value(_ field: Field, label: String, size: CGFloat) -> some View {
        let readout = frame?.fields[field]
        let unit = readout?.currentUnit ?? ""
        return ViewThatFits(in: .horizontal) {
            if !unit.isEmpty, let number = readout?.currentText {
                HStack(alignment: .firstTextBaseline, spacing: unit == "%" ? 2 : 4) {
                    Text(number).font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
                    Text(unit).font(.system(size: 13, weight: .medium)).foregroundStyle(MonitorInk.muted)
                }.fixedSize()
            }
            Text(frame.text(field)).font(.system(size: 15, weight: .medium).monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(frame.spoken(field))
    }

    private func pair(_ first: String, _ a: Field, _ second: String, _ b: Field) -> some View {
        HStack(alignment: .top, spacing: 10) {
            metric(first, a)
            metric(second, b)
        }
    }

    private func metric(_ label: String, _ field: Field) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11, weight: .medium))
                .foregroundStyle(MonitorInk.muted).accessibilityHidden(true)
            value(field, label: label, size: 23)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Explanation: View {
    var title: String
    var bodyText: String
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: 13))
                .foregroundStyle(MonitorInk.muted)
                .frame(width: 24, height: 22)
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.headline)
                Text(bodyText).fixedSize(horizontal: false, vertical: true)
                Button("关闭") { open = false }.keyboardShortcut(.cancelAction)
            }.padding(16).frame(width: 290)
        }
    }
}
