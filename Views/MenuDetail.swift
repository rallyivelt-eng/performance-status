import SwiftUI
import PerformanceStatusCore

struct MenuDetail: View {
    @ObservedObject var store: DashboardStore
    let additional: AdditionalMetrics
    var toggleMetric: @MainActor @Sendable (ChartGroup) -> Void
    var restore: () -> Void
    var quit: () -> Void
    var settings: () -> Void
    var dismiss: () -> Void
    @FocusState private var focused: Action?
    private enum Action: Hashable { case restore, settings, quit }
    private var palette: MonitorPalette { store.menuTheme.palette }
    private var frame: DisplayFrame? { store.frame }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(spacing: 8) {
                        MetricEmblem(symbol: "waveform.path.ecg", color: palette.primary.color, size: 28)
                        Text("本机性能").font(.system(size: 17, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        LiveSection(updates: store.menuUpdates) {
                            Text(frame.map { timeOfDay($0.published.wall) } ?? "采样中")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(MonitorInk.muted)
                                .accessibilityLabel("更新于 " + (frame.map { timeOfDay($0.published.wall) } ?? "采样中"))
                        }
                    }
                    ThemeSelection(store: store, menu: true, compact: true)
                    if store.readoutStyle.location != .icon {
                        ReadoutLayoutPicker(store: store)
                        if store.readoutStyle.layout == .custom {
                            ReadoutGridEditor(store: store)
                            Divider()
                        }
                    }
                    MenuMetricSelection(store: store, toggle: toggleMetric)
                    LiveSection(updates: store.menuUpdates) {
                        if store.visibleModules.contains(.cpu) || store.visibleModules.contains(.memory) {
                            HStack(alignment: .top, spacing: 8) {
                                if store.visibleModules.contains(.cpu) { summaryTile(cpu: true) }
                                if store.visibleModules.contains(.memory) { summaryTile(cpu: false) }
                            }
                        }
                        if store.visibleModules.contains(.disk) {
                            group("启动数据卷所在 APFS 共享容器", symbol: "internaldrive", color: palette.disk.color,
                                  first: ("容器已用", .capacityUsed), second: ("容器可用", .capacityFree), note: frame.capacityNote)
                            Divider()
                            group("启动盘所在物理整盘", symbol: "arrow.left.arrow.right", color: palette.disk.color,
                                  first: ("读取", .diskRead), second: ("写入", .diskWrite))
                        }
                        if store.visibleModules.contains(.network) {
                            group("活动物理网络", symbol: "network", color: palette.network.color,
                                  first: ("接收", .netRx), second: ("发送", .netTx))
                        }
                    }
                    ForEach([DisplayModule.swap, .battery, .processes].filter(store.visibleModules.contains), id: \.self) { module in
                        ExtraPanel(module: module, metrics: additional, palette: palette, compact: true)
                    }
                    if store.visibleModules.isEmpty {
                        Text("尚未选择显示项目").foregroundStyle(MonitorInk.muted)
                        Button("选择显示项目", action: settings)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(spacing: 7) {
                Button("打开主窗口", action: restore)
                    .focused($focused, equals: .restore)
                    .keyboardShortcut(.defaultAction)
                Spacer()
                Button { store.togglePin() } label: {
                    Image(systemName: store.readoutStyle.location.showsStrip ? "pin.fill" : "pin")
                }
                .help(store.readoutStyle.location.showsStrip ? "取消浮条，返回菜单栏" : "固定读数为常驻浮条")
                .accessibilityLabel(store.readoutStyle.location.showsStrip ? "取消浮条" : "固定读数")
                Button(action: settings) { Image(systemName: "gearshape") }
                    .focused($focused, equals: .settings)
                    .accessibilityLabel("显示设置").help("显示设置（⌘,）")
                Button("完全退出", action: quit).focused($focused, equals: .quit)
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
        }
        .tint(palette.primary.color)
        .background {
            let colors = store.windowColors
            LinearGradient(colors: [colors.canvas.color, colors.card.color, colors.card.color],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .onExitCommand(perform: dismiss)
    }

    private func summaryTile(cpu: Bool) -> some View {
        let field: Field = cpu ? .cpu : .memoryPct
        let title = cpu ? "全机 CPU" : "全机内存（估算）"
        let color = cpu ? palette.primary.color : palette.secondary.color
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
            HStack(spacing: 3) {
                Text(frame.text(field, compact: true))
                    .font(.system(size: 21, weight: .semibold, design: .rounded).monospacedDigit())
                    .minimumScaleFactor(0.76).lineLimit(1)
                Spacer(minLength: 1)
                if frame?.fields[field]?.origin != nil,
                   let reading = frame?.charts[cpu ? .cpu : .memory]?.series[cpu ? .cpu : .memory]?.last?.value {
                    ZStack {
                        Circle().stroke(color.opacity(0.16), lineWidth: 3)
                        Circle().trim(from: 0, to: CGFloat(min(1, max(0, reading / 100))))
                            .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Image(systemName: cpu ? "cpu" : "memorychip")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(color)
                    }.frame(width: 28, height: 28)
                }
            }
            if cpu {
                Text("全部逻辑核心").font(.system(size: 10)).foregroundStyle(MonitorInk.muted)
            }
            if !cpu, frame?.fields[.memoryTotal]?.origin != nil {
                Text(frame?.fields[.memoryUsed]?.origin == nil ? "总量 " + frame.text(.memoryTotal) :
                        (frame?.fields[.memoryUsed]?.currentText ?? "") + " / " + frame.text(.memoryTotal))
                    .font(.system(size: 10).monospacedDigit()).foregroundStyle(MonitorInk.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            shape.fill(LinearGradient(colors: [color.opacity(0.14), color.opacity(0.035)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.strokeBorder(color.opacity(0.22), lineWidth: 0.75)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(cpu ? frame.spoken(.cpu) : frame.spoken(.memoryPct) + "，已用 " + frame.spoken(.memoryUsed) + "，总量 " + frame.spoken(.memoryTotal))
    }

    private func group(_ name: String, symbol: String, color: Color,
                       first: (String, Field), second: (String, Field), note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(color).accessibilityHidden(true)
                Text(name).font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            HStack(alignment: .top, spacing: 12) {
                reading(first, ink: color)
                reading(second, ink: second.1 == .netTx ? palette.primary.color : palette.secondary.color)
            }
            if let note {
                if let fraction = store.capacityFraction {
                    GeometryReader { geo in
                        Capsule().fill(color.opacity(0.14))
                        Capsule().fill(LinearGradient(colors: [color, palette.primary.color], startPoint: .leading, endPoint: .trailing))
                            .frame(width: geo.size.width * fraction)
                    }.frame(height: 4).accessibilityHidden(true)
                }
                Text(note).font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(MonitorInk.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func reading(_ item: (String, Field), ink: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if item.1 == .diskRead || item.1 == .netRx {
                    Image(systemName: "arrow.down.left").foregroundStyle(ink)
                } else if item.1 == .diskWrite || item.1 == .netTx {
                    Image(systemName: "arrow.up.right").foregroundStyle(ink)
                }
                Text(item.0).foregroundStyle(MonitorInk.muted)
            }.font(.system(size: 11, weight: .medium))
            Text(frame.text(item.1)).font(.system(size: 14, weight: .medium).monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.0).accessibilityValue(frame.spoken(item.1))
    }
}

/// 菜单详情和显示设置共用同一选择器。
struct MenuMetricSelection: View {
    @ObservedObject var store: DashboardStore
    var toggle: @MainActor @Sendable (ChartGroup) -> Void

    var body: some View {
        let palette = store.menuTheme.palette
        let selected = store.compactMetrics
        let available = store.selectableMetrics
        if !available.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                let custom = store.readoutStyle.layout == .custom
                if !custom {
                    HStack {
                        Text("菜单栏显示").fontWeight(.semibold)
                        Spacer()
                        Text("可多选 · 已选 " + String(selected.count) + " 项")
                            .foregroundStyle(MonitorInk.muted)
                    }
                    .font(.system(size: 11))
                    HStack(spacing: 5) {
                        ForEach(available, id: \.self) { group in
                            let active = selected.contains(group)
                            let last = active && selected.count == 1
                            Button { toggle(group) } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(active ? palette.primary.color : MonitorInk.muted)
                                    Text(group.menuLabel)
                                }
                                .font(.system(size: 12, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 28)
                                .background(active ? palette.primary.color.opacity(0.14) : Color.primary.opacity(0.055),
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(group.menuLabel)
                            .accessibilityValue(active ? "已选中" : "未选中")
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .help(last ? "至少保留一项，请先选择其他指标" : (active ? "从菜单栏移除" : "添加到菜单栏"))
                            .accessibilityHint(last ? "至少保留一项，请先选择其他指标" : "")
                        }
                    }
                }
                if store.readoutStyle.icons == .text {
                    Text("纯文字模式下隐藏图标和统计图，已选图表会保留。")
                        .font(.caption).foregroundStyle(MonitorInk.muted)
                } else {
                    HStack {
                        Text("显示统计图").fontWeight(.semibold)
                        Spacer()
                        let allOn = selected.allSatisfy(store.statusCharts.contains)
                        Button(allOn ? "全部关闭" : "全部开启") {
                            store.setCharts(selected, enabled: !allOn)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(palette.primary.color)
                        .accessibilityLabel(allOn ? "关闭所选指标的全部统计图" : "开启所选指标的全部统计图")
                    }
                    .font(.system(size: 11))
                    .padding(.top, 3)
                    HStack(spacing: 5) {
                        ForEach(available, id: \.self) { group in
                            let active = selected.contains(group)
                            let title = custom && (group == .disk || group == .network) ? group.menuLabel : group.chartName
                            Toggle(title, isOn: Binding(
                                get: { active && store.statusCharts.contains(group) },
                                set: { store.setCharts([group], enabled: $0) }))
                                .toggleStyle(.checkbox)
                                .controlSize(.small)
                                .frame(maxWidth: .infinity)
                                .disabled(!active)
                                .help(active ? group.chartHint(custom: custom) : "先选择" + group.menuLabel)
                                .accessibilityLabel(custom ? group.chartHint(custom: true) : group.menuLabel + "，" + group.chartName)
                        }
                    }
                    .tint(palette.primary.color)
                }
            }
        }
    }
}
