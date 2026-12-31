import SwiftUI
import PerformanceStatusCore

enum DisplayModule: String, CaseIterable {
    case cpu, memory, disk, network, swap, battery, processes

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "内存"
        case .disk: "磁盘"
        case .network: "网络"
        case .swap: "交换空间"
        case .battery: "电池与供电"
        case .processes: "CPU 占用前五的进程"
        }
    }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .disk: "internaldrive"
        case .network: "network"
        case .swap: "arrow.left.arrow.right"
        case .battery: "battery.75percent"
        case .processes: "list.number"
        }
    }

    func ink(_ palette: MonitorPalette) -> Color {
        switch self {
        case .cpu, .battery: palette.primary.color
        case .network: palette.network.color
        case .memory, .swap: palette.secondary.color
        case .disk, .processes: palette.disk.color
        }
    }
}

struct DisplaySettings: View {
    @ObservedObject var store: DashboardStore
    var toggleMetric: @MainActor @Sendable (ChartGroup) -> Void
    var toggle: (DisplayModule, Bool) -> Void

    @State private var tab = 0

    var body: some View {
        let palette = store.theme.palette
        VStack(spacing: 0) {
            Picker("设置分类", selection: $tab) {
                Text("菜单栏与浮条").tag(0)
                Text("主题与外观").tag(1)
                Text("显示项目").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden().padding(16)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if tab == 0 {
                        ReadoutOptions(store: store)
                        MenuMetricSelection(store: store, toggle: toggleMetric)
                            .padding(12)
                            .background(store.windowColors.card.color, in: RoundedRectangle(cornerRadius: 14))
                    } else if tab == 1 {
                        VStack(spacing: 12) {
                            HStack {
                                Text("外观").font(.system(size: 12, weight: .semibold))
                                Spacer()
                                WindowModePicker(store: store).frame(width: 275)
                            }
                            Divider()
                            BackgroundSelection(store: store)
                            Divider()
                            ThemeSelection(store: store, menu: false)
                            Divider()
                            ThemeSelection(store: store, menu: true)
                        }
                        .padding(12)
                        .background(store.windowColors.card.color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    } else {
                        Text("显示项目").font(.system(size: 13, weight: .semibold))
                        VStack(spacing: 0) {
                            ForEach(DisplayModule.allCases, id: \.self) { module in
                                let enabled = store.visibleModules.contains(module)
                                Toggle(isOn: Binding(get: { enabled },
                                                     set: { toggle(module, $0) })) {
                                    HStack(spacing: 9) {
                                        MetricEmblem(symbol: module.symbol, color: module.ink(palette), size: 24)
                                        Text(module.title).font(.system(size: 13, weight: .medium))
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .toggleStyle(DisplaySwitchStyle(accent: palette.primary.color))
                                .accessibilityLabel(module.title)
                                .padding(.horizontal, 13).padding(.vertical, 6)
                                if module != DisplayModule.allCases.last { Divider().padding(.leading, 46) }
                            }
                        }
                        .background(store.windowColors.card.color, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Text("关闭项目会隐藏对应的读数，已选主题和菜单栏组合会保留。")
                            .font(.system(size: 11)).foregroundStyle(MonitorInk.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 18)
            }
        }
        .tint(palette.primary.color)
        .background(store.windowColors.canvas.color)
    }
}

private struct ReadoutOptions: View {
    @ObservedObject var store: DashboardStore
    @Environment(\.colorScheme) private var colorScheme
    private var style: ReadoutStyle { store.readoutStyle }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("读数位置").font(.headline)
                Spacer()
                Button("恢复默认") { store.readoutStyle = ReadoutStyle() }
                    .buttonStyle(.plain).foregroundStyle(store.theme.palette.primary.color)
                    .help("恢复读数的默认位置和样式，保留监控项目与配色")
            }
            Picker("读数位置", selection: $store.readoutStyle.location) {
                ForEach(ReadoutStyle.Location.allCases, id: \.self) { place in
                    Text(place.title).tag(place)
                }
            }.pickerStyle(.segmented).labelsHidden()

            if style.location != .icon {
                Toggle(isOn: $store.backgroundEconomy) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("后台节能").font(.system(size: 13, weight: .medium))
                        Text("后台读数约 2 秒刷新，仍每秒采样。打开主窗口或详情恢复实时显示。")
                            .font(.caption).foregroundStyle(MonitorInk.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }.toggleStyle(.switch)
            }
            if style.location.showsStrip {
                HStack {
                    Text("浮条位置")
                    Spacer()
                    Menu(style.customPoint == nil ? style.corner.title : "自定义") {
                        ForEach(ReadoutStyle.Corner.allCases, id: \.self) { corner in
                            Button(corner.title) { store.readoutStyle.place(corner) }
                        }
                    }.frame(width: 100)
                    Button(style.folded ? "展开浮条" : "收起浮条") { store.readoutStyle.folded.toggle() }
                }
                Text("拖动左侧手柄定位，点读数打开详情。右侧箭头可手动收起或展开，切换应用不会自动折叠。")
                    .font(.caption).foregroundStyle(MonitorInk.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(style.location == .icon ? "菜单栏只保留入口图标，点击查看完整读数。" :
                    "按住 ⌘ 拖动读数可调整顺序。空间不足时 macOS 会折叠菜单栏项目，需要常显可选「常驻浮条」。")
                    .font(.caption).foregroundStyle(MonitorInk.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(store.windowColors.card.color, in: RoundedRectangle(cornerRadius: 14))

        if style.location != .icon {
            VStack(alignment: .leading, spacing: 12) {
                Text("读数样式").font(.headline)
                row("布局") {
                    ReadoutLayoutPicker(store: store)
                }
                if style.layout == .custom {
                    ReadoutGridEditor(store: store)
                    Divider()
                }
                row("字号") {
                    Picker("字号", selection: $store.readoutStyle.size) {
                        ForEach(ReadoutStyle.Size.allCases, id: \.self) { size in
                            Text(size.title).tag(size)
                        }
                    }
                }
                row("图标样式") {
                    Picker("图标样式", selection: $store.readoutStyle.icons) {
                        Text("主题色").tag(ReadoutStyle.Icons.color)
                        Text("单色").tag(ReadoutStyle.Icons.mono)
                        Text("纯文字").tag(ReadoutStyle.Icons.text)
                    }
                }
                if style.icons != .text {
                    row("图标位置") {
                        Picker("图标位置", selection: $store.readoutStyle.side) {
                            Text("文字左侧").tag(ReadoutStyle.Side.left)
                            Text("文字右侧").tag(ReadoutStyle.Side.right)
                        }
                    }
                }
                Divider()
                if style.location.showsNumbers { preview(floating: false) }
                if style.location.showsStrip { preview(floating: true) }
            }
            .padding(14)
            .background(store.windowColors.card.color, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func row<Control: View>(_ title: String, @ViewBuilder _ control: () -> Control) -> some View {
        HStack {
            Text(title).font(.system(size: 12, weight: .medium))
            Spacer()
            control().labelsHidden().pickerStyle(.segmented).frame(width: 265)
        }
    }

    @ViewBuilder private func preview(floating: Bool) -> some View {
        if let image = ChartGroup.summaryImage(store.compactMetrics, charts: store.statusCharts,
                frame: store.frame, nowNS: store.projectionTimeNS ?? 0, theme: store.menuTheme,
                dark: colorScheme == .dark, scale: 2, style: style, grid: store.gridItems, floating: floating) {
            HStack {
                Text(floating ? "浮条预览" : "菜单栏预览")
                Spacer()
                let width = Int(image.size.width) + (floating ? 52 : 2)
                Text((width > 370 ? "横向滚动查看 · " : "") + String(width) + " pt")
                    .monospacedDigit()
            }.font(.caption).foregroundStyle(MonitorInk.muted)
            ScrollView(.horizontal, showsIndicators: true) {
                Image(nsImage: image).fixedSize().padding(.vertical, 4)
                    .accessibilityLabel("读数预览")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("打开监控项目后可预览读数").font(.caption).foregroundStyle(MonitorInk.muted)
        }
    }
}

struct ReadoutLayoutPicker: View {
    @ObservedObject var store: DashboardStore
    var body: some View {
        Picker("布局", selection: $store.readoutStyle.layout) {
            Text("紧凑双行").tag(ReadoutStyle.Layout.compact)
            Text("清晰单行").tag(ReadoutStyle.Layout.inline)
            Text("自由排列").tag(ReadoutStyle.Layout.custom)
        }.pickerStyle(.segmented).labelsHidden()
    }
}

struct ReadoutGridEditor: View {
    @ObservedObject var store: DashboardStore
    @GestureState private var target: Int?
    @State private var editing: ReadoutItem?
    private var style: ReadoutStyle { store.readoutStyle }

    var body: some View {
        let items = store.customItems
        let available = store.availableItems
        if !items.isEmpty {
            let count = items.count
            let minColumns = style.location.showsStrip ? 1 : (count + 1) / 2
            let columns = style.columnCount(count, floating: style.location.showsStrip)
            let rows = (count + columns - 1) / columns
            VStack(alignment: .leading, spacing: 10) {
                selector("显示个数", range: 1...available.count,
                         value: Binding(get: { count }, set: { store.setItemCount($0) }))
                if count > 1 {
                    selector("每行列数", range: minColumns...count,
                             value: Binding(get: { columns }, set: { store.readoutStyle.columns = $0 }))
                }
                HStack {
                    Text("排列位置").fontWeight(.medium)
                    Spacer()
                    Text("\(rows) 行 × \(columns) 列").monospacedDigit().foregroundStyle(MonitorInk.muted)
                }
                GeometryReader { bounds in
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 5), count: columns),
                              alignment: .leading, spacing: 5) {
                        ForEach(items, id: \.self) { item in
                            if let index = items.firstIndex(of: item) {
                                cell(item, index: index, items: items, columns: columns)
                                    .highPriorityGesture(reorder(item, columns: columns, size: bounds.size))
                            }
                        }
                    }
                }
                .frame(height: CGFloat(rows * 35 - 5))
                .coordinateSpace(name: "reading-grid")
                if let editing, let slot = items.firstIndex(of: editing) {
                    choices(editing, slot: slot, items: items)
                } else {
                    Text(count > 1 ? "点格子更换或移除读数，拖动可交换位置。" : "点上方格子，选择想看的读数。")
                        .font(.caption).foregroundStyle(MonitorInk.muted)
                }
                if style.location.showsNumbers && count > 2 && editing == nil {
                    Text(style.location == .both && rows > 2
                         ? "浮条按上方布局显示，菜单栏自动排成两行。"
                         : "菜单栏最多显示两行。想每行只放一项，可选择常驻浮条。")
                        .font(.caption).foregroundStyle(MonitorInk.muted).fixedSize(horizontal: false, vertical: true)
                }
            }.font(.system(size: 12))
            .onChange(of: items) { _, _ in editing = nil }
        } else {
            Text("请先在「显示项目」中开启监控指标。").font(.caption)
        }
    }

    private func selector(_ title: String, range: ClosedRange<Int>, value: Binding<Int>) -> some View {
        HStack {
            Text(title)
            Spacer()
            HStack(spacing: 3) {
                ForEach(range, id: \.self) { number in
                    let selected = number == value.wrappedValue
                    Button { editing = nil; value.wrappedValue = number } label: {
                        Text(String(number)).font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .foregroundStyle(selected ? Color.accentColor : Color.primary)
                            .background(selected ? Color.accentColor.opacity(0.15) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title + "，" + String(number))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(2).frame(maxWidth: 265)
            .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func choices(_ item: ReadoutItem, slot: Int, items: [ReadoutItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("第 \(slot + 1) 格 · " + item.name).fontWeight(.medium)
                Spacer()
                if items.count > 1 {
                    Button("移除") { store.removeItem(at: slot) }
                        .buttonStyle(.plain).foregroundStyle(.red)
                }
                Button("完成") { editing = nil }.controlSize(.small)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(store.availableItems, id: \.self) { choice in
                    choiceButton(choice, current: item, slot: slot, items: items)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
    }

    private func choiceButton(_ choice: ReadoutItem, current item: ReadoutItem,
                              slot: Int, items: [ReadoutItem]) -> some View {
        let active = choice == item
        let swap = !active && items.contains(choice)
        let hint: String = active ? choice.name + "，已选" : (swap ? "与" + choice.name + "交换" : "改为" + choice.name)
        let symbol: String = active ? "checkmark" : "arrow.left.arrow.right"
        return Button {
            store.setItem(choice, at: slot)
            editing = nil
        } label: {
            HStack(spacing: 3) {
                if active || swap {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .medium))
                }
                Text(choice.name).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 26)
            .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityLabel(hint)
        .help(hint)
    }

    private func cell(_ item: ReadoutItem, index: Int, items: [ReadoutItem], columns: Int) -> some View {
        let color = item.group.editorInk(store.menuTheme.palette)
        let selected = target == index || editing == item
        let position = "第 \(index / columns + 1) 行，第 \(index % columns + 1) 列"
        return Button {
            editing = editing == item ? nil : item
        } label: {
            HStack(spacing: 4) {
                if columns < 4 && items.count > 1 {
                    Image(systemName: "line.3.horizontal").font(.system(size: 9, weight: .semibold))
                }
                Text(columns <= 3 ? item.name : item.label)
                    .lineLimit(1).minimumScaleFactor(0.84).font(.system(size: 12, weight: .semibold))
                if items.count == 1 { Image(systemName: "chevron.up.chevron.down").font(.caption) }
            }
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(color.opacity(selected ? 0.18 : 0.08), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(color.opacity(selected ? 0.95 : 0.20)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(position + "，" + item.name)
        .help(position + "，" + item.name + "。点击更换，拖动交换。")
    }

    // Keep reordering local to this grid. No drag data or clipboard is shared.
    private func reorder(_ item: ReadoutItem, columns: Int, size: CGSize) -> some Gesture {
        func slot(_ point: CGPoint) -> Int? {
            guard size.width > 0, CGRect(origin: .zero, size: size).contains(point) else { return nil }
            let column = Int((point.x + 2.5) * CGFloat(columns) / (size.width + 5))
            let row = Int((point.y + 2.5) / 35)
            let index = row * columns + column
            return store.customItems.indices.contains(index) ? index : nil
        }
        return DragGesture(minimumDistance: 4, coordinateSpace: .named("reading-grid"))
            .updating($target) { event, value, _ in value = slot(event.location) }
            .onEnded { event in
                guard let index = slot(event.location), store.customItems[index] != item else { return }
                store.setItem(item, at: index)
            }
    }
}

private extension ChartGroup {
    func editorInk(_ palette: MonitorPalette) -> Color {
        switch self {
        case .cpu: palette.primary.color
        case .memory: palette.secondary.color
        case .disk: palette.disk.color
        case .network: palette.network.color
        }
    }
}

private struct DisplaySwitchStyle: ToggleStyle {
    let accent: Color
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 12) {
                configuration.label
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(configuration.isOn ? accent : MonitorInk.muted.opacity(0.48))
                    Circle().fill(.white).frame(width: 14, height: 14).padding(3)
                }.frame(width: 35, height: 20)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}
