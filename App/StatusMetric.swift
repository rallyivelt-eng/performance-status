import AppKit
import CoreText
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

    func chartHint(custom: Bool) -> String {
        if custom && (self == .disk || self == .network) {
            return menuLabel + " · 各方向独立显示最近 60 秒的速率趋势"
        }
        return chartExplanation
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

    // Bounded to one tinted glyph per group. Replace it on appearance changes.
    @MainActor private static var symbols: [ChartGroup: (ink: NSColor, image: NSImage)] = [:]

    @MainActor private func drawSymbol(_ rect: NSRect, ink: NSColor) {
        let image: NSImage
        if let cached = Self.symbols[self], cached.ink == ink {
            image = cached.image
        } else {
            guard let symbolImage = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [ink])) else { return }
            Self.symbols[self] = (ink, symbolImage)
            image = symbolImage
        }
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

    @MainActor private func drawChart(_ chart: Chart, frame: DisplayFrame, now: UInt64,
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

    // Share the same shaped line between measurement and drawing. Only static
    // labels are cached; changing readings never grow the cache.
    private struct GlyphLine {
        let line: CTLine
        let width: CGFloat
        let baseline: CGFloat

        init(_ string: String, font: NSFont, color: NSColor) {
            let text = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
            line = CTLineCreateWithAttributedString(text)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
            baseline = (ascent - descent) / 2
        }

        func draw(_ context: CGContext, x: CGFloat, midY: CGFloat) {
            context.textPosition = CGPoint(x: x, y: midY - baseline)
            CTLineDraw(line, context)
        }
    }

    private struct LabelKey: Hashable {
        let label: String
        let points: CGFloat
        let dark: Bool
    }
    @MainActor private static var labels: [LabelKey: GlyphLine] = [:]

    // The menu bar limits vertical room. The floating panel can grow in both axes.
    private struct Column {
        var items: [ReadoutItem] = []
        let groups: [ChartGroup]
        let rows: [(label: String, value: String)]
        let textWidth: CGFloat
        let iconWidth: CGFloat
        var iconSpace: CGFloat { iconWidth > 0 ? iconWidth + 3 : 0 }
    }

    @MainActor static func summaryImage(_ metrics: [ChartGroup], charts: Set<ChartGroup>, frame: DisplayFrame?,
                             nowNS: UInt64, theme: MonitorTheme, dark: Bool, scale: CGFloat,
                             style: ReadoutStyle, grid: [ReadoutItem], floating: Bool = false) -> NSImage? {
        guard !metrics.isEmpty else { return nil }
        let palette = theme.palette
        let count = style.columnCount(grid.count, floating: floating)
        let gridRows = count > 0 ? (grid.count + count - 1) / count : 0
        let inline = style.layout == .inline || gridRows == 1
        let singleFont = style.fontSize(single: true, floating: floating)
        let pairFont = style.fontSize(single: false, floating: floating)
        let gridFont = style.fontSize(single: gridRows == 1, floating: floating)
        let height: CGFloat = !floating ? 21 : gridRows > 0
            ? CGFloat(gridRows) * (gridFont + 7) : (inline ? singleFont + 8 : pairFont * 2 + 10)
        let foreground: NSColor = dark ? .white : .black
        func value(_ field: Field) -> String {
            guard let readout = frame?.fields[field] else { return "采样中" }
            return readout.currentText + readout.currentUnit
        }
        var columns: [Column] = []
        func add(_ groups: [ChartGroup], _ rows: [(String, String)], width: CGFloat, graph: CGFloat) {
            let hasGraph = groups.contains(where: charts.contains)
            let icons: CGFloat = style.icons == .text ? 0 : (hasGraph ? graph : 12)
            let factor = rows.count == 1 ? singleFont / 13 : pairFont / 10
            let padding: CGFloat = floating ? 6 : 0
            columns.append(Column(groups: groups, rows: rows, textWidth: ceil(width * factor) + padding,
                                  iconWidth: ceil(icons * (floating ? 1.35 : 1))))
        }
        if count > 0 {
            // Fill left to right. Each column shares widths and baseline spacing,
            // including columns whose last row has no cell.
            for index in 0..<count {
                let items = stride(from: index, to: grid.count, by: count).map { grid[$0] }
                let hasChart = items.contains { charts.contains($0.group) }
                let hasRate = items.contains(where: \.isRate)
                let textWidth = ceil((hasRate ? 6.55 : 5.55) * gridFont) + (floating ? 5 : 0)
                let iconWidth: CGFloat = style.icons == .text ? 0 :
                    (hasChart ? (floating ? 26 : 18) : (floating ? 16 : 12))
                columns.append(Column(items: items, groups: items.map(\.group),
                    rows: items.map { ($0.label, value($0.field)) }, textWidth: textWidth, iconWidth: iconWidth))
            }
        } else {
            let percentages = metrics.filter { $0 == .cpu || $0 == .memory }
            if inline {
                for group in percentages {
                    add([group], [(group.menuLabel, value(group == .cpu ? .cpu : .memoryPct))], width: 67, graph: 20)
                }
            } else if !percentages.isEmpty {
                let rows = percentages.map { ($0.menuLabel, value($0 == .cpu ? .cpu : .memoryPct)) }
                let graph: CGFloat = charts.contains(.cpu) && percentages.contains(.cpu) ? 19 : 13
                if percentages.count == 1 && metrics.count > 1 {
                    add(percentages, [("",rows[0].0), ("",rows[0].1)], width: 39, graph: graph)
                } else {
                    add(percentages, rows, width: rows.count == 1 ? 67 : 56, graph: graph)
                }
            }
            for group in metrics where group == .disk || group == .network {
                let disk = group == .disk
                let first = disk ? "读" : "收", second = disk ? "写" : "发"
                let a = value(disk ? .diskRead : .netRx), b = value(disk ? .diskWrite : .netTx)
                if inline {
                    add([group], [(first, a + "  " + second + " " + b)], width: 172, graph: 23)
                } else {
                    add([group], [(first,a), (second,b)], width: 61, graph: disk ? 16 : 18)
                }
            }
        }
        let gap: CGFloat = floating || inline ? 14 : 5
        let width = columns.reduce(CGFloat.zero) { $0 + $1.textWidth + $1.iconSpace }
            + gap * CGFloat(columns.count - 1)
        // 透明画布，只绘制前景。按状态按钮所在菜单栏的外观选择字色和主题色。
        // Rasterize once per changed frame. AppKit can composite the bitmap
        // repeatedly without laying out text or retaining the full snapshot.
        let bounds = NSRect(x: 0, y: 0, width: width + 5, height: height)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale),
            pixelsHigh: Int(bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let transform = NSAffineTransform()
        transform.scale(by: scale)
        transform.concat()
        do {
            var x: CGFloat = 2.5
            for (index, column) in columns.enumerated() {
                if (floating || inline) && index > 0 {
                    foreground.withAlphaComponent(0.20).setFill()
                    NSBezierPath(rect: NSRect(x: x - gap / 2, y: 3, width: 0.5, height: height - 6)).fill()
                }
                let rowHeight = height / CGFloat(max(1, gridRows))
                func center(_ line: Int) -> CGFloat { height - (CGFloat(line) + 0.5) * rowHeight }
                let iconX = x + (style.side == .left ? 0 : column.textWidth + 3)
                let textX = x + (style.side == .left ? column.iconSpace : 0)
                for (line, group) in column.groups.enumerated() where column.iconWidth > 0 {
                    let shared = column.groups.count == 2
                    let iconHeight = gridRows > 0 ? min(rowHeight - 1, floating ? 21 : 16) : shared ? height / 2 - 1 : min(height - 3, floating ? 24 : 17)
                    let midY = gridRows > 0 ? center(line) : shared ? (line == 0 ? height * 0.75 : height * 0.25) : bounds.midY
                    let slot = NSRect(x: iconX, y: midY - iconHeight / 2, width: column.iconWidth, height: iconHeight)
                    let item = gridRows > 0 ? column.items[line] : nil
                    let ink = style.icons == .color ? group.accent(palette, secondary: item?.secondary ?? false, dark: dark) : foreground
                    let fields = item.map { [$0.field] } ?? group.statusFields
                    if charts.contains(group), let frame, let chart = frame.charts[group],
                       fields.contains(where: { frame.fields[$0]?.origin != nil }) {
                        if let item, item.isRate {
                            let values = chart.series[item.series] ?? []
                            Self.line(values, now: nowNS, in: slot.insetBy(dx: 1, dy: 1),
                                      peak: values.compactMap(\.value).max() ?? 0, ink: ink)
                        } else {
                            group.drawChart(chart, frame: frame, now: nowNS, in: slot, ink: ink,
                                            other: style.icons == .color ? group.accent(palette, secondary: true, dark: dark) : foreground)
                        }
                    } else {
                        group.drawSymbol(slot, ink: ink)
                    }
                }
                for (line, row) in column.rows.enumerated() {
                    let single = column.rows.count == 1
                    let midY = gridRows > 0 ? center(line) : single ? bounds.midY : (line == 0 ? height * 0.75 : height * 0.25)
                    let points = gridRows > 0 ? gridFont : (single ? singleFont : pairFont)
                    let group = column.groups.count > 1 ? column.groups[line] : column.groups[0]
                    let cg = context.cgContext
                    var allowed = column.textWidth
                    if !row.label.isEmpty {
                        let key = LabelKey(label: row.label, points: points, dark: dark)
                        let label: GlyphLine
                        if let cached = labels[key] {
                            label = cached
                        } else {
                            label = GlyphLine(row.label, font: .systemFont(ofSize: points - 1, weight: .medium), color: foreground)
                            labels[key] = label
                        }
                        label.draw(cg, x: textX, midY: midY)
                        allowed -= label.width + 2
                    }
                    let color = style.icons == .color && row.label.isEmpty && line == 0
                        ? group.accent(palette, secondary: false, dark: dark) : foreground
                    func reading(_ size: CGFloat) -> GlyphLine {
                        GlyphLine(row.value, font: .monospacedDigitSystemFont(ofSize: size, weight: .semibold), color: color)
                    }
                    var text = reading(points)
                    if text.width > allowed { text = reading(points * allowed / text.width) }
                    let inset = column.textWidth - text.width
                    text.draw(cg, x: textX + (row.label.isEmpty ? inset / 2 : inset), midY: midY)
                }
                x += column.textWidth + column.iconSpace + gap
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = bounds.size
        let image = NSImage(size: bounds.size)
        image.addRepresentation(bitmap)
        image.isTemplate = false
        return image
    }
}
