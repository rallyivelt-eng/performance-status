import AppKit
import Combine
import PerformanceStatusCore

// Only the live regions subscribe to frame changes. Preferences and window
// chrome change independently, and a closed popover has no work to do.
final class FrameUpdates: ObservableObject {
    let objectWillChange = ObservableObjectPublisher()
}

@MainActor
final class DashboardStore: ObservableObject {
    private(set) var frame: DisplayFrame?
    let dashboardUpdates = FrameUpdates()
    let menuUpdates = FrameUpdates()
    var menuOpen = false
    private(set) var projectionTimeNS: UInt64?
    // Occlusion suspends updates without destroying the scroll view or its position.
    var dashboardCovered = false
    var dashboardLive: Bool { canDrawDashboard && !dashboardCovered }
    var sampleSequence: UInt64 { raw?.sequence ?? 0 }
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
    @Published var backgroundEconomy = false {
        didSet { if oldValue != backgroundEconomy { onStatusChange?() } }
    }
    @Published var readoutStyle = ReadoutStyle() {
        didSet { if oldValue != readoutStyle { onStatusChange?() } }
    }

    func togglePin() {
        var next = readoutStyle
        next.location = next.location.showsStrip ? .menu : .floating
        next.folded = false
        readoutStyle = next
    }

    @Published private(set) var statusCharts: Set<ChartGroup> = []
    var visibleCharts: [ChartGroup] {
        guard readoutStyle.icons != .text,
              readoutStyle.location.showsNumbers || (readoutStyle.location.showsStrip && !readoutStyle.folded) else { return [] }
        return compactMetrics.filter(statusCharts.contains)
    }
    private var onStatusChange: (() -> Void)?

    func configureAppearance(preferences: UserDefaults?, refresh: @escaping () -> Void) {
        windowMode = preferences?.string(forKey: "appearance.mode").flatMap(WindowMode.init(rawValue:)) ?? .system
        backgroundTone = preferences?.string(forKey: "appearance.background").flatMap(BackgroundTone.init(rawValue:)) ?? .theme
        theme = preferences?.string(forKey: "appearance.theme").flatMap(MonitorTheme.init(rawValue:)) ?? .aurora
        menuOverride = preferences?.string(forKey: "appearance.menu").flatMap(MonitorTheme.init(rawValue:))
        backgroundEconomy = preferences?.bool(forKey: "backgroundEconomy") ?? false
        if let data = preferences?.data(forKey: "readoutStyle"),
           let saved = try? JSONDecoder().decode(ReadoutStyle.self, from: data) {
            readoutStyle = saved
        }
        let charts = preferences?.stringArray(forKey: "menuBarCharts") ?? []
        statusCharts = Set(charts.compactMap(ChartGroup.init(rawValue:)))
        onStatusChange = { [weak self] in
            guard let self else { return }
            preferences?.set(self.backgroundEconomy, forKey: "backgroundEconomy")
            if let data = try? JSONEncoder().encode(self.readoutStyle) {
                preferences?.set(data, forKey: "readoutStyle")
            }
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
    private var legacyMetrics: [ChartGroup] {
        let available = selectableMetrics
        let selected = available.filter(statusMetrics.contains)
        return selected.isEmpty ? Array(available.prefix(1)) : selected
    }

    var availableItems: [ReadoutItem] {
        let available = selectableMetrics
        return ReadoutItem.allCases.filter { available.contains($0.group) }
    }

    var customItems: [ReadoutItem] {
        let available = availableItems
        let order = readoutStyle.slots ?? available.filter { statusMetrics.contains($0.group) }
        var seen = Set<ReadoutItem>()
        let items = order.filter { available.contains($0) && seen.insert($0).inserted }
        return items.isEmpty ? Array(available.prefix(1)) : items
    }

    var compactMetrics: [ChartGroup] {
        guard readoutStyle.layout == .custom else { return legacyMetrics }
        var seen = Set<ChartGroup>()
        return customItems.map(\.group).filter { seen.insert($0).inserted }
    }

    var gridItems: [ReadoutItem] { readoutStyle.layout == .custom ? customItems : [] }

    var compactFields: [Field] {
        readoutStyle.layout == .custom ? customItems.map(\.field) : compactMetrics.flatMap(\.statusFields)
    }

    // Keep hidden modules' cells in place so re-enabling a module restores them.
    private func saveItems(_ items: [ReadoutItem]) {
        let available = availableItems
        guard !items.isEmpty, Set(items).count == items.count, items.allSatisfy(available.contains) else { return }
        let previous = readoutStyle.slots ?? ReadoutItem.allCases.filter { statusMetrics.contains($0.group) }
        var replacements = items.makeIterator()
        var next = previous.compactMap { available.contains($0) ? replacements.next() : $0 }
        next.append(contentsOf: replacements)
        readoutStyle.slots = next
    }

    func setItemCount(_ count: Int) {
        let available = availableItems
        guard (1...6).contains(count), count <= available.count else { return }
        let current = customItems
        let pool = current + available.filter { !current.contains($0) }
        saveItems(Array(pool.prefix(count)))
    }

    func setItem(_ item: ReadoutItem, at index: Int) {
        var order = customItems
        guard order.indices.contains(index), availableItems.contains(item) else { return }
        if let old = order.firstIndex(of: item) {
            order.swapAt(old, index)
        } else {
            order[index] = item
        }
        saveItems(order)
    }

    func removeItem(at index: Int) {
        var order = customItems
        guard order.count > 1, order.indices.contains(index) else { return }
        order.remove(at: index)
        saveItems(order)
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
        // Keep the sampler's history while the only remaining UI is a static icon.
        // Reopening a surface explicitly projects the latest raw snapshot.
        if !dashboardLive && !menuOpen && !readoutStyle.location.showsNumbers &&
            (!readoutStyle.location.showsStrip || readoutStyle.folded) {
            expiry?.invalidate()
            expiry = nil
            return
        }
        if canDeferReadout(snapshot) { return }
        project()
    }

    // Skip at most one normal presentation. Keep the existing expiry timer
    // armed so a stalled stream can never leave an expired value on screen.
    private func canDeferReadout(_ sample: MetricSnapshot) -> Bool {
        guard backgroundEconomy, !dashboardLive, !menuOpen, let frame,
              sample.sequence == frame.sequence &+ 1,
              sample.published.monoNS >= frame.published.monoNS,
              sample.published.monoNS - frame.published.monoNS < 1_500_000_000,
              let deadline = frame.nextDeadlineNS, now() < deadline else { return false }
        func current(_ field: Field, _ reading: Reading<Fraction>) -> Bool {
            if case .noActiveLink = reading, case .noActiveLink = frame.fields[field]?.state { return true }
            guard let before = frame.fields[field]?.origin, let after = reading.origin else { return false }
            return before.session == after.session && before.epoch == after.epoch
        }
        return compactFields.allSatisfy { field in
            switch field {
            case .cpu: current(field, sample.cpuPct)
            case .memoryPct: current(field, sample.memoryPct)
            case .diskRead: current(field, sample.diskRead)
            case .diskWrite: current(field, sample.diskWrite)
            case .netRx: current(field, sample.netRx)
            case .netTx: current(field, sample.netTx)
            default: false
            }
        }
    }

    func project(at override: UInt64? = nil) {
        expiry?.invalidate()
        expiry = nil
        guard let raw else { return }
        let time = override ?? now()
        var charts = Set(visibleCharts)
        if dashboardLive {
            charts.formUnion(selectableMetrics)
        } else if menuOpen {
            // Only the two percentage dials in the menu need extra chart data.
            charts.formUnion(selectableMetrics.filter { $0 == .cpu || $0 == .memory })
        }
        let compactFields = dashboardLive || menuOpen ? nil : Set(self.compactFields)
        let next = MetricFormat.render(raw, nowNS: time, chartGroups: charts, fields: compactFields,
                                       chartIntervalNS: compactFields != nil && backgroundEconomy ? 2_000_000_000 : 1_000_000_000)
        // The native status button consumes onFrame directly. Hidden SwiftUI
        // windows must not re-layout in response to background samples.
        if dashboardLive { dashboardUpdates.objectWillChange.send() }
        if menuOpen { menuUpdates.objectWillChange.send() }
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
