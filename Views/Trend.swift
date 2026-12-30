import SwiftUI
import PerformanceStatusCore

struct Trend: View {
    var chart: Chart?
    var anchor: UInt64?
    var primary: Series
    var secondary: Series?
    var name: String
    var directions: String
    var colors: (Color, Color)
    var percent: Bool
    var readouts: String

    private var unit: String { chart?.chartUnit ?? (percent ? "%" : "B/s") }
    private var peak: Double {
        if percent { return 100 }
        let maximum = chart?.series.values.lazy.flatMap { $0 }.compactMap(\.value).max() ?? 0
        guard maximum > 0 else { return 1 }
        let order = pow(10, floor(log10(maximum)))
        return ceil(maximum / order) * order
    }

    private var axis: String {
        if percent { return directions }
        let limit = peak.formatted(.number.precision(.fractionLength(0...2)))
        return "0–" + limit + " " + unit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(percent ? "最近 60 秒" : "60 秒 · " + directions)
                Spacer(minLength: 2)
                Text(axis)
            }.font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(MonitorInk.muted)
            Canvas { context, size in
                let area = CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3)
                var grid = Path()
                for fraction in [0.0, 0.5, 1.0] {
                    let y = area.minY + fraction * area.height
                    grid.move(to: CGPoint(x: area.minX, y: y))
                    grid.addLine(to: CGPoint(x: area.maxX, y: y))
                }
                context.stroke(grid, with: .color(MonitorInk.muted.opacity(0.24)),
                               style: StrokeStyle(lineWidth: 0.65, dash: [2, 3]))
                let end = max(anchor ?? 0, chart?.series.values.compactMap { $0.last?.timeNS }.max() ?? 0)
                let endTime = Double(end)
                let maximum = peak
                for (index, series) in [primary, secondary].compactMap({ $0 }).enumerated() {
                    let ink = index == 0 ? colors.0 : colors.1
                    let stroke = StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round, dash: index == 0 ? [] : [4, 3])
                    var path = Path()
                    var fill = Path()
                    var segment: UInt64?
                    var last: CGPoint?
                    for sample in chart?.series[series] ?? [] {
                        if percent, let previous = last, sample.value == nil || segment != sample.segment {
                            fill.addLine(to: CGPoint(x: previous.x, y: area.maxY))
                            fill.closeSubpath()
                        }
                        guard let value = sample.value else { segment = nil; last = nil; continue }
                        let elapsed = max(0, endTime - Double(sample.timeNS)) / 60_000_000_000
                        let point = CGPoint(x: area.maxX - min(1, elapsed) * area.width,
                                            y: area.maxY - min(1, max(0, value / maximum)) * area.height)
                        if segment != sample.segment {
                            path.move(to: point)
                            context.fill(Path(ellipseIn: CGRect(x: point.x - 1.4, y: point.y - 1.4, width: 2.8, height: 2.8)), with: .color(ink))
                        } else {
                            path.addLine(to: point)
                        }
                        if percent {
                            if segment != sample.segment {
                                fill.move(to: CGPoint(x: point.x, y: area.maxY))
                            }
                            fill.addLine(to: point)
                        }
                        segment = sample.segment
                        last = point
                    }
                    if percent {
                        if let last {
                            fill.addLine(to: CGPoint(x: last.x, y: area.maxY))
                            fill.closeSubpath()
                        }
                        context.fill(fill, with: .linearGradient(Gradient(colors: [ink.opacity(0.25), ink.opacity(0.015)]),
                            startPoint: CGPoint(x: 0, y: area.minY), endPoint: CGPoint(x: 0, y: area.maxY)))
                    }
                    context.stroke(path, with: .color(ink), style: stroke)
                    if let last {
                        context.fill(Path(ellipseIn: CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6)), with: .color(ink.opacity(0.25)))
                        context.fill(Path(ellipseIn: CGRect(x: last.x - 1.8, y: last.y - 1.8, width: 3.6, height: 3.6)), with: .color(ink))
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name + "，最近 60 秒趋势，" + directions)
        .accessibilityValue(readouts + "，图轴单位 " + unit + "，缺失样本处断线")
    }
}
