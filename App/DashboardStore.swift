import AppKit
import PerformanceStatusCore

@MainActor
final class DashboardStore: ObservableObject {
    @Published private(set) var frame: DisplayFrame?
    private(set) var projectionTimeNS: UInt64?
    @Published var canDrawDashboard = true
    @Published var hideFailed = false
    @Published private(set) var statusMetrics: Set<ChartGroup> = [.cpu, .memory]
    @Published private(set) var visibleModules = Set(DisplayModule.allCases)

    @Published private(set) var windowMode: WindowMode = .system
    @Published private(set) var backgroundTone: BackgroundTone = .theme
    var windowColors: WindowColors { backgroundTone.colors(for: theme) }

    @Published private(set) var theme: MonitorTheme = .aurora
    @Published private(set) var menuOverride: MonitorTheme?
    var menuTheme: MonitorTheme { menuOverride ?? theme }
    @Published private(set) var statusCharts: Set<ChartGroup> = []
    var visibleCharts: [ChartGroup] { compactMetrics.filter(statusCharts.contains) }
    private var onStatusChange: (() -> Void)?

    func configureAppearance(preferences: UserDefaults?, refresh: @escaping () -> Void) {
        windowMode = preferences?.string(forKey: "appearance.mode").flatMap(WindowMode.init(rawValue:)) ?? .system
        backgroundTone = preferences?.string(forKey: "appearance.background").flatMap(BackgroundTone.init(rawValue:)) ?? .theme
        theme = preferences?.string(forKey: "appearance.theme").flatMap(MonitorTheme.init(rawValue:)) ?? .aurora
        menuOverride = preferences?.string(forKey: "appearance.menu").flatMap(MonitorTheme.init(rawValue:))
        let charts = preferences?.stringArray(forKey: "menuBarCharts") ?? []
        statusCharts = Set(charts.compactMap(ChartGroup.init(rawValue:)))
        onStatusChange = { [weak self] in
            guard let self else { return }
            preferences?.set(self.windowMode.rawValue, forKey: "appearance.mode")
            preferences?.set(self.backgroundTone.rawValue, forKey: "appearance.background")
            preferences?.set(self.theme.rawValue, forKey: "appearance.theme")
            preferences?.set(self.menuOverride?.rawValue, forKey: "appearance.menu")
            preferences?.set(ChartGroup.allCases.filter(self.statusCharts.contains).map(\.rawValue), forKey: "menuBarCharts")
            refresh()
        }
    }

    func chooseWindowMode(_ mode: WindowMode) {
        guard windowMode != mode else { return }
        windowMode = mode
        onStatusChange?()
    }

    func chooseBackground(_ tone: BackgroundTone) {
        guard backgroundTone != tone else { return }
        backgroundTone = tone
        onStatusChange?()
    }

    func chooseTheme(_ choice: MonitorTheme?, menu: Bool) {
        if menu { menuOverride = choice } else if let choice { theme = choice }
        onStatusChange?()
    }

    // 图表偏好独立保留，隐藏指标时既不绘图也不占位。
    func setCharts(_ groups: [ChartGroup], enabled: Bool) {
        let active = Set(groups).intersection(compactMetrics)
        guard !active.isEmpty else { return }
        statusCharts = enabled ? statusCharts.union(active) : statusCharts.subtracting(active)
        onStatusChange?()
    }

    var selectableMetrics: [ChartGroup] {
        ChartGroup.allCases.filter { group in
            DisplayModule(rawValue: group.rawValue).map(visibleModules.contains) == true
        }
    }

    // 隐藏模块只影响当前显示，不清空用户保存的组合。
    var compactMetrics: [ChartGroup] {
        let available = selectableMetrics
        let selected = available.filter(statusMetrics.contains)
        return selected.isEmpty ? Array(available.prefix(1)) : selected
    }

    var visibleFields: [Field] {
        Field.allCases.filter { field in
            switch field {
            case .cpu: visibleModules.contains(.cpu)
            case .memoryPct, .memoryUsed, .memoryTotal: visibleModules.contains(.memory)
            case .capacityUsed, .capacityFree, .diskRead, .diskWrite: visibleModules.contains(.disk)
            case .netRx, .netTx: visibleModules.contains(.network)
            }
        }
    }

    func setVisibleModules(_ modules: Set<DisplayModule>) {
        guard modules != visibleModules else { return }
        visibleModules = modules
    }

    func restoreStatusMetrics(from preferences: UserDefaults?) {
        if let ids = preferences?.stringArray(forKey: "menuBarMetrics") {
            let saved = Set(ids.compactMap(ChartGroup.init(rawValue:)))
            if !saved.isEmpty { statusMetrics = saved }
        } else if let id = preferences?.string(forKey: "menuBarMetric"),
                  let old = ChartGroup(rawValue: id) {
            // 首次从单指标版本升级，保留原指标并补一个常用读数。
            statusMetrics = [old, old == .cpu ? .memory : .cpu]
        }
    }

    func toggleStatusMetric(_ group: ChartGroup) {
        guard selectableMetrics.contains(group) else { return }
        var visible = Set(compactMetrics)
        if visible.contains(group) {
            guard visible.count > 1 else { return }
            visible.remove(group)
        } else {
            visible.insert(group)
        }
        statusMetrics = statusMetrics.subtracting(selectableMetrics).union(visible)
    }

    private var raw: MetricSnapshot?
    var capacityFraction: CGFloat? {
        guard frame?.fields[.capacityUsed]?.origin != nil, let value = raw?.capacity.value, value.totalB > 0 else { return nil }
        return CGFloat(value.usedB) / CGFloat(value.totalB)
    }
    private var expiry: Timer?
    private let now: () -> UInt64
    private let onFrame: (DisplayFrame, UInt64) -> Void

    init(now: @escaping () -> UInt64, onFrame: @escaping (DisplayFrame, UInt64) -> Void) {
        self.now = now
        self.onFrame = onFrame
    }

    func receive(_ snapshot: MetricSnapshot) {
        raw = snapshot
        project()
    }

    func project(at override: UInt64? = nil) {
        expiry?.invalidate()
        expiry = nil
        guard let raw else { return }
        let time = override ?? now()
        let next = MetricFormat.render(raw, nowNS: time)
        projectionTimeNS = time
        frame = next
        onFrame(next, time)
        guard override == nil, let deadline = next.nextDeadlineNS else { return }
        let interval = Double(deadline > time ? deadline - time : 0) / 1_000_000_000
        let timer = Timer(timeInterval: max(0.001, interval), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.project() }
        }
        expiry = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func projectBoundary(_ command: String) {
        guard let raw else { return }
        switch command {
        case "boundary-3s":
            if let time = raw.cpuPct.origin?.at.monoNS { project(at: time + 3_000_000_000) }
        case "boundary-over-3s":
            if let time = raw.cpuPct.origin?.at.monoNS { project(at: time + 3_000_000_001) }
        case "boundary-capacity":
            if let time = raw.capacity.origin?.at.monoNS { project(at: time + 10_000_000_000) }
        default: break
        }
        // 恢复正常计时，避免单次检查取消正式投影。
        let timer = Timer(timeInterval: 0.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.project() }
        }
        expiry = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        expiry?.invalidate()
        expiry = nil
        raw = nil
    }
}

extension Optional where Wrapped == DisplayFrame {
    func text(_ field: Field, compact: Bool = false) -> String {
        guard let readout = self?.fields[field] else { return "采样中" }
        if case .unavailable(.denied) = readout.state { return "不可用：系统未提供访问权限" }
        let separator = compact && readout.currentUnit == "%" ? "" : " "
        return readout.currentUnit.isEmpty ? readout.currentText : readout.currentText + separator + readout.currentUnit
    }

    func spoken(_ field: Field) -> String {
        guard let readout = self?.fields[field] else { return "采样中" }
        if case .unavailable(.denied) = readout.state { return "不可用，系统未提供访问权限" }
        return readout.accessibilityValue
    }

    var capacityNote: String {
        let date = self?.fields[.capacityUsed]?.origin?.at.wall
        return "可用不含可清除空间" + (date.map { " · 容量更新于 " + timeOfDay($0) } ?? "")
    }
}

func timeOfDay(_ date: Date) -> String {
    date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
}
