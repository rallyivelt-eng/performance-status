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

    var body: some View {
        let palette = store.theme.palette
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("主题与显示").font(.system(size: 21, weight: .bold)).accessibilityAddTraits(.isHeader)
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
                MenuMetricSelection(store: store, toggle: toggleMetric)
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
            .padding(18)
        }
        .tint(palette.primary.color)
        .background(store.windowColors.canvas.color)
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
