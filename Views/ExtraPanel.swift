import SwiftUI

struct ExtraPanel: View {
    let module: DisplayModule
    @ObservedObject var metrics: AdditionalMetrics
    let palette: MonitorPalette
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 10) {
            HStack(spacing: 7) {
                MetricEmblem(symbol: module.symbol, color: module.ink(palette), size: compact ? 21 : 25)
                Text(module.title).font(.system(size: compact ? 13 : 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            switch module {
            case .swap: swap
            case .battery: battery
            case .processes: processes
            default: EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var swap: some View {
        switch metrics.swap {
        case .loading: message("采样中")
        case .unavailable: message("交换空间数据不可用")
        case .value(let usage):
            HStack(alignment: .top, spacing: 14) {
                statistic("已使用", bytes(usage.usedBytes))
                statistic("交换空间总量", bytes(usage.totalBytes))
            }
        }
    }

    @ViewBuilder private var battery: some View {
        switch metrics.battery {
        case .loading: message("采样中")
        case .unavailable: message("电池与供电数据不可用")
        case .value(let battery):
            if battery.hasBattery {
                HStack(alignment: .top, spacing: 14) {
                    statistic("电量", battery.percent.map { "\($0)%" } ?? "不可用")
                    statistic("供电来源", battery.source)
                }
                message(battery.charging ? "正在充电" : (battery.percent == 100 ? "已充满" : "未充电"))
            } else {
                HStack(alignment: .top, spacing: 14) {
                    statistic("电池", "无电池")
                    statistic("供电来源", battery.source)
                }
            }
        }
    }

    @ViewBuilder private var processes: some View {
        message("仅列本机可读取的进程 · 单个逻辑核为 100%")
        switch metrics.processes {
        case .loading: message("采样中，等待连续读数")
        case .unavailable: message("进程数据不可用")
        case .value(let values):
            if values.isEmpty {
                message("暂无可读取的进程")
            } else {
                ForEach(Array(values.prefix(5).enumerated()), id: \.element.pid) { offset, process in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(offset + 1)").foregroundStyle(MonitorInk.muted).frame(minWidth: 13, alignment: .leading)
                        Text(process.name).lineLimit(1).truncationMode(.middle).help(process.name)
                        Spacer(minLength: 3)
                        Text(process.cpuPercent.formatted(.number.precision(.fractionLength(1))) + "%")
                            .fontWeight(.semibold).fixedSize()
                    }
                    .font(.system(size: compact ? 12 : 13).monospacedDigit())
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func bytes(_ bytes: UInt64) -> String {
        let gib = Double(bytes) / 1_073_741_824
        if bytes > 0 && gib < 0.01 { return "<0.01 GiB" }
        return gib.formatted(.number.precision(.fractionLength(2))) + " GiB"
    }

    private func statistic(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.system(size: 11)).foregroundStyle(MonitorInk.muted)
            Text(value).font(.system(size: compact ? 14 : 18, weight: .semibold, design: .rounded).monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: compact ? 11 : 12)).foregroundStyle(MonitorInk.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
