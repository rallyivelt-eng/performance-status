import AppKit
import PerformanceStatusCore

extension ChartGroup {
    var menuLabel: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "内存"
        case .disk: "磁盘"
        case .network: "网络"
        }
    }

    var statusFields: [Field] {
        switch self {
        case .cpu: [.cpu]
        case .memory: [.memoryPct]
        case .disk: [.diskRead, .diskWrite]
        case .network: [.netRx, .netTx]
        }
    }

    func statusTitle(_ frame: DisplayFrame?) -> String {
        func value(_ field: Field) -> String {
            guard let readout = frame?.fields[field] else { return "采样中" }
            return readout.currentUnit.isEmpty ? readout.currentText : frame.text(field, compact: true)
        }
        switch self {
        case .cpu: return "CPU " + value(.cpu)
        case .memory: return "内存 " + value(.memoryPct)
        case .disk: return "盘读 " + value(.diskRead) + "  写 " + value(.diskWrite)
        case .network: return "网收 " + value(.netRx) + "  发 " + value(.netTx)
        }
    }

    func statusDescription(_ frame: DisplayFrame?) -> String {
        let description: String
        switch self {
        case .cpu: description = "全机 CPU，" + frame.spoken(.cpu)
        case .memory: description = "全机内存占用估算，" + frame.spoken(.memoryPct)
        case .disk: description = "启动物理整盘，读取 " + frame.spoken(.diskRead) + "，写入 " + frame.spoken(.diskWrite)
        case .network: description = "活动物理网络，接收 " + frame.spoken(.netRx) + "，发送 " + frame.spoken(.netTx)
        }
        return description
    }

    var chartName: String {
        switch self {
        case .cpu: "折线"
        case .memory: "占比环"
        case .disk: "读写条"
        case .network: "双向线"
        }
    }

    var chartExplanation: String {
        switch self {
        case .cpu: "CPU · 最近 60 秒使用率，纵轴 0–100%"
        case .memory: "内存 · 圆环表示当前估算占用比例"
        case .disk: "磁盘 · 上读下写，按当前较快方向的速度等比例显示"
        case .network: "网络 · 上收下发，最近 60 秒共用速率刻度"
        }
    }

    private var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .disk: "internaldrive"
        case .network: "network"
        }
    }

    private func accent(_ palette: MonitorPalette, secondary: Bool, dark: Bool) -> NSColor {
        let pair: AccentPair
        switch self {
        case .cpu: pair = palette.primary
        case .memory: pair = palette.secondary
        case .disk: pair = secondary ? palette.secondary : palette.disk
        case .network: pair = secondary ? palette.primary : palette.network
        }
        return AccentPair.rgb(dark ? pair.dark : pair.light)
    }

    private func drawSymbol(_ rect: NSRect, ink: NSColor) {
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [ink])) else { return }
        let scale = min(rect.width / image.size.width, rect.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                              width: size.width, height: size.height))
    }

    // 时间轴固定为 60 秒，保留采样器给出的缺口与分段。
    private static func line(_ points: [ChartPoint], now: UInt64, in rect: NSRect,
                             peak: Double, downward: Bool = false, ink: NSColor) {
        let path = NSBezierPath()
        path.lineWidth = 1.2
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        var segment: UInt64?
        ink.set()
        for sample in points {
            guard let value = sample.value, sample.timeNS <= now, now - sample.timeNS <= 60_000_000_000 else {
                segment = nil
                continue
            }
            let age = Double(now - sample.timeNS) / 60_000_000_000
            let level = peak > 0 ? min(1, max(0, value / peak)) : 0
            let point = NSPoint(x: rect.maxX - age * rect.width,
                                y: downward ? rect.maxY - level * rect.height : rect.minY + level * rect.height)
            if segment == sample.segment {
                path.line(to: point)
            } else {
                path.move(to: point)
                NSBezierPath(ovalIn: NSRect(x: point.x - 0.75, y: point.y - 0.75, width: 1.5, height: 1.5)).fill()
            }
            segment = sample.segment
        }
        path.stroke()
    }

    private func drawChart(_ chart: Chart, frame: DisplayFrame, now: UInt64,
                           in box: NSRect, ink: NSColor, other: NSColor) {
        let plot = box.insetBy(dx: 1, dy: 1)
        switch self {
        case .cpu:
            Self.line(chart.series[.cpu] ?? [], now: now, in: plot, peak: 100, ink: ink)
        case .memory:
            guard let percent = chart.series[.memory]?.last?.value else { return }
            let center = NSPoint(x: box.midX, y: box.midY)
            let radius = (min(box.width, box.height) - 2) / 2
            let ring = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                                   width: radius * 2, height: radius * 2))
            ring.lineWidth = box.height < 12 ? 1.8 : 2.5
            ink.withAlphaComponent(0.32).setStroke()
            ring.stroke()
            guard percent > 0 else { return }
            ink.setStroke()
            if percent >= 100 { ring.stroke(); return }
            let arc = NSBezierPath()
            arc.lineWidth = ring.lineWidth
            arc.move(to: NSPoint(x: center.x, y: center.y + radius))
            arc.appendArc(withCenter: center, radius: radius, startAngle: 90,
                          endAngle: 90 - 3.6 * percent, clockwise: true)
            arc.stroke()
        case .disk:
            let read = chart.series[.diskRead]?.last?.value
            let write = chart.series[.diskWrite]?.last?.value
            guard frame.fields[.diskRead]?.origin != nil, frame.fields[.diskWrite]?.origin != nil,
                  let read, let write else {
                // 缺一方向时无法比较，保留图标及各自的实际读数或错误状态。
                drawSymbol(box, ink: ink)
                return
            }
            let faster = max(read, write)
            for (value, y, color) in [(read, plot.midY + 3.5, ink), (write, plot.midY - 3.5, other)] {
                if value == 0 {
                    color.withAlphaComponent(0.6).setFill()
                    NSBezierPath(rect: NSRect(x: plot.minX, y: y - 1.5, width: 0.5, height: 3)).fill()
                    continue
                }
                let length = (value / faster) * plot.width
                color.setFill()
                let bar = NSRect(x: plot.minX, y: y - 1.5, width: max(1, length), height: 3)
                NSBezierPath(roundedRect: bar, xRadius: 1, yRadius: 1).fill()
            }
        case .network:
            let peak = chart.series.values.compactMap { $0.compactMap(\.value).max() }.max() ?? 0
            let half = plot.height / 2 - 1
            let rx = NSRect(x: plot.minX, y: plot.midY + 1, width: plot.width, height: half)
            let tx = NSRect(x: plot.minX, y: plot.minY, width: plot.width, height: half)
            if frame.fields[.netRx]?.origin != nil {
                Self.line(chart.series[.netRx] ?? [], now: now, in: rx, peak: peak, ink: ink)
            }
            if frame.fields[.netTx]?.origin != nil {
                Self.line(chart.series[.netTx] ?? [], now: now, in: tx, peak: peak, downward: true, ink: other)
            }
        }
    }

    // CPU 和内存共用一列；每个吞吐指标占一列，读写或收发分行。
    private struct Column {
        let groups: [ChartGroup]
        let rows: [(label: String, value: String)]
        let textWidth: CGFloat
        let iconWidth: CGFloat
    }

    static func summaryImage(_ metrics: [ChartGroup], charts: Set<ChartGroup>, frame: DisplayFrame?,
                             nowNS: UInt64, theme: MonitorTheme, dark: Bool) -> NSImage {
        let palette = theme.palette
        func value(_ field: Field) -> String {
            guard let readout = frame?.fields[field] else { return "采样中" }
            return readout.currentText + readout.currentUnit
        }

        var columns: [Column] = []
        let percentages = metrics.filter { $0 == .cpu || $0 == .memory }
        if !percentages.isEmpty {
            let iconWidth: CGFloat = percentages.contains(.cpu) && charts.contains(.cpu) ? 20 : 13
            let rows = percentages.map { ($0.menuLabel, value($0 == .cpu ? .cpu : .memoryPct)) }
            if percentages.count == 1 && metrics.count > 1 {
                // 只有一个百分比时与速率列对齐，避免三选反而比四选更宽。
                columns.append(Column(groups: percentages, rows: [("", rows[0].0), ("", rows[0].1)], textWidth: 38, iconWidth: iconWidth))
            } else {
                columns.append(Column(groups: percentages, rows: rows, textWidth: rows.count == 1 ? 66 : 56, iconWidth: iconWidth))
            }
        }
        if metrics.contains(.disk) {
            columns.append(Column(groups: [.disk], rows: [("读", value(.diskRead)), ("写", value(.diskWrite))], textWidth: 61, iconWidth: charts.contains(.disk) ? 17 : 13))
        }
        if metrics.contains(.network) {
            columns.append(Column(groups: [.network], rows: [("收", value(.netRx)), ("发", value(.netTx))], textWidth: 61, iconWidth: charts.contains(.network) ? 19 : 13))
        }
        let gap: CGFloat = 5
        let width = columns.reduce(CGFloat.zero) { $0 + $1.textWidth + 2 + $1.iconWidth }
            + gap * CGFloat(max(0, columns.count - 1))
        // 透明画布，只绘制前景。按状态按钮所在菜单栏的外观选择字色和主题色。
        let image = NSImage(size: NSSize(width: width + 5, height: 21), flipped: false) { [columns] bounds in
            let foreground: NSColor = dark ? .white : .black
            var x: CGFloat = 2.5
            for column in columns {
                for (line, group) in column.groups.enumerated() {
                    let shared = column.groups.count == 2
                    let height: CGFloat = shared ? 9.5 : 16
                    let midY: CGFloat = shared ? (line == 0 ? 15.5 : 5.5) : bounds.midY
                    let slot = NSRect(x: x, y: midY - height / 2, width: column.iconWidth, height: height)
                    let ink = group.accent(palette, secondary: false, dark: dark)
                    if charts.contains(group), let frame, let chart = frame.charts[group],
                       group.statusFields.contains(where: { frame.fields[$0]?.origin != nil }) {
                        group.drawChart(chart, frame: frame, now: nowNS, in: slot, ink: ink,
                                        other: group.accent(palette, secondary: true, dark: dark))
                    } else {
                        group.drawSymbol(slot, ink: ink)
                    }
                }
                x += column.iconWidth + 2
                for (line, row) in column.rows.enumerated() {
                    let single = column.rows.count == 1
                    let midY: CGFloat = single ? bounds.midY : (line == 0 ? 15.5 : 5.5)
                    let group = column.groups.count == 2 ? column.groups[line] : column.groups[0]
                    let ink = group.accent(palette, secondary: line == 1, dark: dark)
                    let label = row.label as NSString
                    let labelStyle: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: single ? 11 : 9, weight: .bold),
                        .foregroundColor: foreground
                    ]
                    let size = label.size(withAttributes: labelStyle)
                    label.draw(at: NSPoint(x: x, y: midY - size.height / 2), withAttributes: labelStyle)

                    // 按列右对齐，单位换挡时保持菜单栏宽度不变。
                    let text = row.value as NSString
                    let points: CGFloat = single ? 12 : 9.5
                    var style: [NSAttributedString.Key: Any] = [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: points, weight: .semibold),
                        .foregroundColor: row.label.isEmpty && line == 0 ? ink : foreground
                    ]
                    let allowed = column.textWidth - size.width - (row.label.isEmpty ? 0 : 2)
                    let measured = text.size(withAttributes: style).width
                    if measured > allowed {
                        style[.font] = NSFont.monospacedDigitSystemFont(ofSize: points * allowed / measured, weight: .semibold)
                    }
                    let textSize = text.size(withAttributes: style)
                    let inset = column.textWidth - textSize.width
                    text.draw(at: NSPoint(x: x + (row.label.isEmpty ? inset / 2 : inset),
                                          y: midY - textSize.height / 2), withAttributes: style)
                }
                x += column.textWidth + gap
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}
