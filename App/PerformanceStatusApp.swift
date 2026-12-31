import AppKit
import SwiftUI
import PerformanceStatusCore

@main
struct PerformanceStatusApp {
    @MainActor static func main() {
        let application = NSApplication.shared
        let coordinator = WindowCoordinator(qa: QAChannel.connect())
        application.setActivationPolicy(.regular)
        application.delegate = coordinator
        application.run()
        withExtendedLifetime(coordinator) {}
    }
}

private final class MonitorWindow: NSWindow {
    var requestHide: (() -> Void)?

    override func performMiniaturize(_ sender: Any?) { requestHide?() }
    override func miniaturize(_ sender: Any?) { requestHide?() }
}

private final class ReceiptPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class WindowCoordinator: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private let qa: QAChannel?
    private let sampler: Sampler
    private let additional: AdditionalMetrics
    private let preferences: UserDefaults?
    private lazy var store = DashboardStore(now: { Stamp.now.monoNS }) { [weak self] frame, time in self?.display(frame, at: time) }
    private static let minimumSize = NSSize(width: 760, height: 620)
    private let window = MonitorWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
                                       styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                       backing: .buffered, defer: false)
    private struct StatusRenderKey: Equatable {
        let title: String
        let theme: MonitorTheme
        let dark: Bool
        let scale: CGFloat
        let style: ReadoutStyle
        let stripDark: Bool
    }
    private var strip: ReadoutPanel?
    private var staticStatus: StatusRenderKey?
    private var status: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var details: NSPopover?
    private var receipt: ReceiptPanel?
    private var receiptTimer: Timer?
    private var stream: Task<Void, Never>?
    private var powerEvent: Task<Void, Never>?
    private var capacityUpdate: Task<Void, Never>?
    private var actionEpoch: UInt64 = 0
    private var terminating = false
    private var terminationReplied = false
    private let windowIdentity = UUID().uuidString

    init(qa: QAChannel?) {
        self.qa = qa
        self.sampler = qa?.makeSampler() ?? Sampler()
        additional = AdditionalMetrics(fixtures: qa != nil && ProcessInfo.processInfo.arguments.contains("--fixtures"))
        if qa == nil {
            preferences = .standard
        } else if let id = ProcessInfo.processInfo.environment["PS_QA_PREFERENCES_ID"], let uuid = UUID(uuidString: id) {
            preferences = UserDefaults(suiteName: "PerformanceStatus.qa." + uuid.uuidString)
        } else {
            preferences = nil
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let ids = preferences?.stringArray(forKey: "visibleModules") {
            store.setVisibleModules(Set(ids.compactMap(DisplayModule.init(rawValue:))))
        }
        store.restoreStatusMetrics(from: preferences)
        store.configureAppearance(preferences: preferences) { [weak self] in
            guard let self else { return }
            self.applyWindowAppearance()
            self.store.project()
            if self.store.frame == nil { self.updateStatus(nil) }
        }
        window.appearance = store.windowMode.appearance
        configureMainMenu()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        registerStatus()
        window.title = "Performance Status"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.delegate = self
        let dashboard = NSHostingView(rootView: Dashboard(store: store, additional: additional,
            hide: { [weak self] in self?.hide("exitButton") }, quit: { NSApp.terminate(nil) },
            settings: { [weak self] in self?.openSettings() }))
        dashboard.sizingOptions = []
        window.contentView = dashboard
        window.contentMinSize = Self.minimumSize
        window.minSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: Self.minimumSize)).size
        window.requestHide = { [weak self] in self?.hide("minimize") }
        window.center()
        let notifications = NSWorkspace.shared.notificationCenter
        notifications.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        notifications.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        restore()
        qa?.listen { [weak self] command in self?.handleQA(command) }

        stream = Task { [weak self, sampler] in
            let values = await sampler.updates()
            guard !Task.isCancelled else { return }
            await sampler.start()
            for await value in values {
                guard !Task.isCancelled, let self, !self.terminating else { break }
                self.store.receive(value)
            }
        }
    }

    private func configureMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let application = NSMenu()
        let settings = application.addItem(withTitle: "显示设置…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        application.addItem(.separator())
        application.addItem(withTitle: "完全退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = application
        main.addItem(appItem)

        let windowsItem = NSMenuItem()
        let windows = NSMenu(title: "窗口")
        let restore = windows.addItem(withTitle: "打开主窗口", action: #selector(openWindow), keyEquivalent: "1")
        restore.target = self
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowsItem.submenu = windows
        main.addItem(windowsItem)

        NSApp.mainMenu = main
        NSApp.windowsMenu = windows
    }

    // 只改变应用窗口。状态栏按钮仍按系统菜单栏自身的外观绘制。
    private func applyWindowAppearance() {
        let appearance = store.windowMode.appearance
        window.appearance = appearance
        settingsWindow?.appearance = appearance
        receipt?.appearance = appearance
        strip?.appearance = appearance
        details?.appearance = appearance ?? NSApp.appearance
        details?.contentViewController?.view.appearance = appearance ?? NSApp.appearance
    }

    private func registerStatus() {
        guard status == nil, qa?.registrationFails != true else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = item.button else {
            NSStatusBar.system.removeStatusItem(item)
            return
        }
        if qa == nil { item.autosaveName = "PerformanceStatus.Readout" }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentSize = NSSize(width: 340, height: 590)
        popover.contentViewController = NSHostingController(rootView: MenuDetail(store: store, additional: additional,
            toggleMetric: { [weak self] group in self?.toggleMetric(group) },
            restore: { [weak self] in self?.details?.close(); self?.restore() },
            quit: { NSApp.terminate(nil) }, settings: { [weak self] in self?.openSettings() },
            dismiss: { [weak self] in self?.details?.close() }))
        button.target = self
        button.action = #selector(toggleDetails)
        status = item
        staticStatus = nil
        details = popover
        applyWindowAppearance()
        updateStatus(store.frame)
    }

    @objc private func screensChanged() {
        staticStatus = nil
        strip?.reposition()
        updateStatus(store.frame)
    }

    @objc private func foldStrip() { store.readoutStyle.folded.toggle() }

    private func floatingPanel() -> ReadoutPanel {
        if let strip { return strip }
        let panel = ReadoutPanel(owner: self, open: #selector(openFromStrip), collapse: #selector(foldStrip))
        panel.appearance = store.windowMode.appearance
        panel.onDrop = { [weak self] point, screen in
            guard let self else { return }
            var next = self.store.readoutStyle
            next.customPoint = point
            next.displayID = screen
            self.store.readoutStyle = next
            self.strip?.reposition()
        }
        strip = panel
        return panel
    }

    private func updateStatus(_ frame: DisplayFrame?) {
        guard !terminating, let button = status?.button else { return }
        let style = store.readoutStyle
        let metrics = store.compactMetrics
        let showStrip = style.location.showsStrip && !metrics.isEmpty
        let showMenu = style.location.showsNumbers && !metrics.isEmpty
        if !showStrip && strip?.isVisible == true { strip?.orderOut(nil) }
        let panel = showStrip ? floatingPanel() : nil
        let stripDark = panel?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let now = store.projectionTimeNS ?? Stamp.now.monoNS
        let grid = store.gridItems
        let title = (grid.isEmpty ? metrics.map { $0.statusTitle(frame) } :
            grid.map { $0.name + " " + frame.text($0.field, compact: true) }).joined(separator: "  ·  ")
        let appearance = qa == nil ? button.effectiveAppearance : (NSApp.appearance ?? button.effectiveAppearance)
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let scale = button.window?.backingScaleFactor ?? 2
        let key = StatusRenderKey(title: (showMenu || (showStrip && !style.folded)) ? title : "", theme: store.menuTheme, dark: dark, scale: scale,
                                  style: style, stripDark: stripDark)
        let visibleCharts = store.visibleCharts
        if visibleCharts.isEmpty && staticStatus == key { return }
        staticStatus = visibleCharts.isEmpty ? key : nil
        let descriptions = visibleCharts.map { $0.chartHint(custom: !grid.isEmpty) }
        let description = (grid.isEmpty ? metrics.map { $0.statusDescription(frame) } :
            grid.map { $0.name + "，" + frame.spoken($0.field) }).joined(separator: "；")
            + (descriptions.isEmpty ? "" : "。" + descriptions.joined(separator: "；")) + "。打开性能详情"
        let tip = ([title] + descriptions).joined(separator: "\n")
        if let panel {
            let image = style.folded ? nil : ChartGroup.summaryImage(metrics, charts: store.statusCharts, frame: frame,
                nowNS: now, theme: store.menuTheme, dark: stripDark,
                scale: panel.screen?.backingScaleFactor ?? scale, style: style, grid: grid, floating: true)
            panel.update(image, style: style, title: tip, spoken: description)
        }
        guard showMenu else {
            if status?.length != NSStatusItem.squareLength || button.image == nil {
                status?.length = NSStatusItem.squareLength
                button.title = ""
                button.imagePosition = .imageOnly
                button.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: nil)
                button.toolTip = "本机性能 · 打开详情和显示设置"
                button.setAccessibilityLabel("本机性能，打开详情和显示设置")
            }
            return
        }
        guard let image = ChartGroup.summaryImage(metrics, charts: store.statusCharts, frame: frame,
                  nowNS: now, theme: store.menuTheme, dark: dark, scale: scale, style: style, grid: grid) else { return }
        let length = image.size.width + 2
        if status?.length != length { status?.length = length }
        if !button.title.isEmpty { button.title = "" }
        if button.imagePosition != .imageOnly { button.imagePosition = .imageOnly }
        button.image = image
        button.toolTip = tip
        button.setAccessibilityLabel(description)
    }

    private func toggleMetric(_ metric: ChartGroup) {
        store.toggleStatusMetric(metric)
        let ids = ChartGroup.allCases.filter(store.statusMetrics.contains).map(\.rawValue)
        preferences?.set(ids, forKey: "menuBarMetrics")
        store.project()
        if store.frame == nil { updateStatus(nil) }
    }

    private func display(_ frame: DisplayFrame, at time: UInt64) {
        updateStatus(frame)
        qa?.presentation(frame, at: time, surface: "status", fields: store.compactFields)
        if store.dashboardLive { qa?.presentation(frame, at: time, surface: "window", fields: store.visibleFields) }
        if store.menuOpen { qa?.presentation(frame, at: time, surface: "menu", fields: store.visibleFields) }
    }

    @objc private func toggleDetails() {
        guard let button = status?.button, status?.isVisible == true else { return }
        showDetails(from: button, edge: .minY)
    }

    @objc private func openFromStrip() {
        guard let strip, strip.isVisible, !store.readoutStyle.folded else { return }
        let below = strip.frame.midY > (strip.screen?.visibleFrame.midY ?? 0)
        showDetails(from: strip.readout, edge: below ? .minY : .maxY)
    }

    private func showDetails(from button: NSView, edge: NSRectEdge) {
        guard !terminating, let details else { return }
        if details.isShown {
            details.close()
        } else {
            let height = min(590, (button.window?.screen?.visibleFrame.height ?? 540) - 28)
            details.contentSize = NSSize(width: 340, height: height)
            details.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func popoverDidShow(_ notification: Notification) {
        store.menuOpen = true
        updateAdditionalSampling()
        recordAction("menuOpened")
        store.project()
    }

    func popoverDidClose(_ notification: Notification) {
        store.menuOpen = false
        updateAdditionalSampling()
        recordAction("menuClosed")
    }

    @objc private func openWindow() { restore() }

    @objc private func openSettings() {
        guard !terminating else { return }
        details?.close()
        store.project()
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: DisplaySettings(store: store,
                toggleMetric: { [weak self] group in self?.toggleMetric(group) },
                toggle: { [weak self] module, enabled in self?.setModule(module, enabled: enabled) }))
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 448, height: 680),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
            controller.sizingOptions = []
            panel.contentViewController = controller
            panel.setContentSize(NSSize(width: 448, height: 680))
            panel.title = "显示设置"
            panel.isReleasedWhenClosed = false
            panel.tabbingMode = .disallowed
            panel.center()
            settingsWindow = panel
            applyWindowAppearance()
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        recordAction("settingsOpened")
    }

    private func setModule(_ module: DisplayModule, enabled: Bool) {
        var next = store.visibleModules
        if enabled { next.insert(module) } else { next.remove(module) }
        setModules(next)
    }

    private func setModules(_ modules: Set<DisplayModule>) {
        store.setVisibleModules(modules)
        preferences?.set(DisplayModule.allCases.filter(modules.contains).map(\.rawValue), forKey: "visibleModules")
        store.project()
        if store.frame == nil { updateStatus(nil) }
        updateAdditionalSampling()
    }

    private func updateAdditionalSampling() {
        let observing = !terminating && (store.dashboardLive || store.menuOpen)
        capacityUpdate?.cancel()
        let needsCapacity = observing && store.visibleModules.contains(.disk)
        capacityUpdate = Task { [sampler] in
            guard !Task.isCancelled else { return }
            await sampler.setCapacityVisible(needsCapacity)
        }
        additional.setEnabled(swap: observing && store.visibleModules.contains(.swap),
                              battery: observing && store.visibleModules.contains(.battery),
                              processes: observing && store.visibleModules.contains(.processes))
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        restore()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide("close")
        return false
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard !terminating, store.canDrawDashboard else { return }
        let covered = !window.isVisible || !window.occlusionState.contains(.visible)
        guard store.dashboardCovered != covered else { return }
        store.dashboardCovered = covered
        updateAdditionalSampling()
        store.project()
    }

    private func restore() {
        guard !terminating else { return }
        actionEpoch &+= 1
        dismissReceipt()
        store.hideFailed = false
        store.canDrawDashboard = true
        details?.close()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        store.dashboardCovered = !window.occlusionState.contains(.visible)
        updateAdditionalSampling()
        store.project()
        recordAction("restore")
    }

    private func hide(_ reason: String) {
        guard !terminating, window.isVisible else { return }
        actionEpoch &+= 1
        registerStatus()
        guard status != nil, qa?.registrationFails != true, let panel = showReceipt() else {
            store.hideFailed = true
            recordAction("hideFailed", trigger: reason)
            return
        }
        store.hideFailed = false
        store.canDrawDashboard = false
        window.orderOut(nil)
        updateAdditionalSampling()
        let generation = actionEpoch
        let timer = Timer(timeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.actionEpoch == generation else { return }
                self.dismissReceipt()
            }
        }
        receiptTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
            .announcement: Self.receiptText, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
        recordAction("hide", trigger: reason)
    }

    private static let receiptText = "已收起，监控仍在运行。可从 Dock 打开主窗口。"

    private func showReceipt() -> NSPanel? {
        guard qa?.receiptFails != true, let screen = window.screen, screen.visibleFrame.width >= 320 else { return nil }
        let label = NSTextField(wrappingLabelWithString: Self.receiptText)
        label.alignment = .center
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.setAccessibilityLabel(Self.receiptText)
        let panel = ReceiptPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 58),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .controlBackgroundColor
        panel.contentView?.wantsLayer = true
        panel.contentView?.layer?.cornerRadius = 11
        panel.contentView?.layer?.masksToBounds = true
        panel.isOpaque = false
        panel.contentView?.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        if let content = panel.contentView {
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
                label.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
                label.centerYAnchor.constraint(equalTo: content.centerYAnchor)
            ])
        }
        panel.appearance = window.effectiveAppearance
        panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - 160, y: screen.visibleFrame.maxY - 80))
        panel.orderFrontRegardless()
        guard panel.isVisible else { return nil }
        receipt = panel
        return panel
    }

    private func dismissReceipt() {
        receiptTimer?.invalidate()
        receiptTimer = nil
        guard let receipt else { return }
        receipt.orderOut(nil)
        self.receipt = nil
        recordAction("receiptDismissed")
    }

    @objc private func willSleep() { enqueuePower(wake: false) }
    @objc private func didWake() { enqueuePower(wake: true) }

    private func enqueuePower(wake: Bool) {
        guard !terminating else { return }
        if wake { additional.resume() } else { additional.suspend() }
        let previous = powerEvent
        powerEvent = Task { [weak self, sampler] in
            await previous?.value
            guard !Task.isCancelled else { return }
            if wake { await sampler.didWake() } else { await sampler.willSleep() }
            if let self, !self.terminating {
                self.store.project()
                self.recordAction(wake ? "wake" : "sleep")
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        strip?.orderOut(nil)
        strip = nil
        NotificationCenter.default.removeObserver(self)
        additional.stop()
        capacityUpdate?.cancel()
        settingsWindow?.close()
        actionEpoch &+= 1
        dismissReceipt()
        details?.close()
        window.orderOut(nil)
        if let status { NSStatusBar.system.removeStatusItem(status) }
        status = nil
        store.stop()
        stream?.cancel()
        powerEvent?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        recordAction("terminating")
        Task.detached { [weak self, sampler] in
            await sampler.stop()
            RunLoop.main.perform(inModes: [.modalPanel, .common]) { [weak self] in
                MainActor.assumeIsolated {
                    self?.recordAction("stopped")
                    self?.finishTermination()
                }
            }
        }
        // 异常源也不能把系统停在终止回调里。
        let timeout = Timer(timeInterval: 1.6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recordAction("terminationDeadline")
                self?.finishTermination()
            }
        }
        RunLoop.main.add(timeout, forMode: .modalPanel)
        RunLoop.main.add(timeout, forMode: .common)
        return .terminateLater
    }

    private func finishTermination() {
        guard !terminationReplied else { return }
        terminationReplied = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    private func styleName(_ appearance: NSAppearance?) -> String {
        guard let appearance else { return "none" }
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? "dark" : "light"
    }

    private func recordAction(_ event: String, trigger: String = "") {
        qa?.emit(["event": event, "trigger": trigger, "timeNS": Stamp.now.monoNS, "actionEpoch": actionEpoch,
                  "window": windowIdentity, "windowNumber": window.windowNumber, "visible": window.isVisible,
                  "miniaturized": window.isMiniaturized, "receipt": receipt?.isVisible == true,
                  "registered": status != nil && qa?.registrationFails != true, "statusVisible": status?.isVisible == true,
                  "sequence": terminating ? (store.frame?.sequence ?? 0) : store.sampleSequence, "dashboardLive": store.dashboardLive, "width": window.contentLayoutRect.width,
                  "height": window.contentLayoutRect.height,
                  "detailsWindowNumber": details?.contentViewController?.view.window?.windowNumber ?? 0,
                  "receiptWindowNumber": receipt?.windowNumber ?? 0, "statusWidth": status?.button?.frame.width ?? 0,
                  "statusMetric": store.compactMetrics.first?.rawValue ?? "none", "statusTitle": (store.compactMetrics.isEmpty ? status?.button?.title : status?.button?.toolTip) ?? "",
                  "visibleModules": DisplayModule.allCases.filter(store.visibleModules.contains).map(\.rawValue),
                  "settingsVisible": settingsWindow?.isVisible == true,
                  "mode": store.windowMode.rawValue, "background": store.backgroundTone.rawValue,
                  "windowStyle": styleName(window.effectiveAppearance),
                  "settingsStyle": styleName(settingsWindow?.effectiveAppearance),
                  "detailStyle": styleName(details?.contentViewController?.view.effectiveAppearance),
                  "theme": store.theme.rawValue, "menuTheme": store.menuTheme.rawValue,
                  "followsTheme": store.menuOverride == nil, "template": status?.button?.image?.isTemplate ?? true,
                  "statusMetrics": store.compactMetrics.map(\.rawValue),
                  "slots": store.gridItems.map(\.rawValue),
                  "menuColumns": store.readoutStyle.columnCount(store.gridItems.count, floating: false),
                  "stripColumns": store.readoutStyle.columnCount(store.gridItems.count, floating: true),
                  "statusCharts": store.visibleCharts.map(\.rawValue),
                  "economy": store.backgroundEconomy, "displaySequence": store.frame?.sequence ?? 0,
                  "location": store.readoutStyle.location.rawValue, "layout": store.readoutStyle.layout.rawValue,
                  "size": store.readoutStyle.size.rawValue, "icons": store.readoutStyle.icons.rawValue,
                  "side": store.readoutStyle.side.rawValue, "corner": store.readoutStyle.corner.rawValue,
                  "stripVisible": strip?.isVisible == true, "folded": store.readoutStyle.folded,
                  "stripWidth": strip?.frame.width ?? 0, "stripHeight": strip?.frame.height ?? 0,
                  "stripX": strip?.frame.minX ?? 0, "stripY": strip?.frame.minY ?? 0,
                  "statusHasTrend": !store.visibleCharts.isEmpty && status?.button?.image != nil])
    }

    private func handleQA(_ command: String) {
        guard !terminating, let qa else { return }
        switch command {
        case "restore": restore()
        case "reopen": _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: window.isVisible)
        case "minimize": window.performMiniaturize(nil)
        case "close": window.performClose(nil)
        case "hide": hide("exitButton")
        case "quit": NSApp.terminate(nil)
        case "sleep": enqueuePower(wake: false)
        case "wake": enqueuePower(wake: true)
        case "light", "dark", "system":
            let appearance: NSAppearance? = switch command {
            case "light": NSAppearance(named: .aqua)
            case "dark": NSAppearance(named: .darkAqua)
            default: nil
            }
            NSApp.appearance = appearance
            applyWindowAppearance()
            updateStatus(store.frame)
        case "minimum": window.setContentSize(Self.minimumSize)
        case "default": window.setContentSize(NSSize(width: 900, height: 680))
        case "conceal-status": status?.isVisible = false
        case "reveal-status": status?.isVisible = true
        case "fail-register":
            qa.registrationFails = true
            if let status { NSStatusBar.system.removeStatusItem(status) }
            status = nil
        case "allow-register": qa.registrationFails = false; registerStatus()
        case "fail-receipt": qa.receiptFails = true
        case "allow-receipt": qa.receiptFails = false
        case "menu": toggleDetails()
        case "strip-menu": openFromStrip()
        case "strip-fold": foldStrip()
        case "style-reset": store.readoutStyle = ReadoutStyle()
        case "pin": store.togglePin()
        case "economy-on", "economy-off": store.backgroundEconomy = command == "economy-on"
        case "strip-move": strip?.onDrop?(CGPoint(x: 0.28, y: 0.6), nil)
        case "dismiss-menu": details?.close()
        case "usage": qa.reportUsage()
        case "inspect": recordAction("inspect")
        case "inspect-extras": qa.reportAdditional(additional)
        case "settings", "open-settings": openSettings()
        case "close-settings": settingsWindow?.close()
        case "reset-test-preferences":
            if let id = ProcessInfo.processInfo.environment["PS_QA_PREFERENCES_ID"], let uuid = UUID(uuidString: id) {
                preferences?.removePersistentDomain(forName: "PerformanceStatus.qa." + uuid.uuidString)
            }
        case "charts-on", "charts-off":
            store.setCharts(store.compactMetrics, enabled: command == "charts-on")
        case "show-all": setModules(Set(DisplayModule.allCases))
        case "hide-all": setModules([])
        case "capture-status":
            MenuBarEvidence.capture(status: status, strip: strip, details: details, window: window, settings: settingsWindow, qa: qa)
        case "metric-cpu", "metric-memory", "metric-disk", "metric-network":
            if let group = ChartGroup(rawValue: String(command.dropFirst("metric-".count))) { toggleMetric(group) }
        case "boundary-3s", "boundary-over-3s", "boundary-capacity":
            recordAction(command)
            store.projectBoundary(command)
        default:
            let parts = command.split(separator: "-")
            if parts.count == 2, parts[0] == "count", let count = Int(parts[1]) {
                store.setItemCount(count)
            } else if parts.count == 2, parts[0] == "columns", let count = Int(parts[1]), (1...6).contains(count) {
                store.readoutStyle.columns = count
            } else if parts.count == 3, parts[0] == "cell", let index = Int(parts[1]),
                      let item = ReadoutItem(rawValue: String(parts[2])) {
                store.setItem(item, at: index)
            } else if parts.count == 2, parts[0] == "remove", let index = Int(parts[1]) {
                store.removeItem(at: index)
            } else if command.hasPrefix("location-"), let value = ReadoutStyle.Location(rawValue: String(command.dropFirst(9))) {
                store.readoutStyle.location = value
            } else if command.hasPrefix("layout-"), let value = ReadoutStyle.Layout(rawValue: String(command.dropFirst(7))) {
                store.readoutStyle.layout = value
            } else if command.hasPrefix("size-"), let value = ReadoutStyle.Size(rawValue: String(command.dropFirst(5))) {
                store.readoutStyle.size = value
            } else if command.hasPrefix("icons-"), let value = ReadoutStyle.Icons(rawValue: String(command.dropFirst(6))) {
                store.readoutStyle.icons = value
            } else if command.hasPrefix("side-"), let value = ReadoutStyle.Side(rawValue: String(command.dropFirst(5))) {
                store.readoutStyle.side = value
            } else if command.hasPrefix("corner-"), let value = ReadoutStyle.Corner(rawValue: String(command.dropFirst(7))) {
                store.readoutStyle.place(value)
            } else if command.hasPrefix("chart-"), let group = ChartGroup(rawValue: String(command.dropFirst(6))) {
                store.setCharts([group], enabled: !store.statusCharts.contains(group))
            } else if command.hasPrefix("mode-"), let mode = WindowMode(rawValue: String(command.dropFirst("mode-".count))) {
                store.chooseWindowMode(mode)
            } else if command.hasPrefix("background-"), let tone = BackgroundTone(rawValue: String(command.dropFirst("background-".count))) {
                store.chooseBackground(tone)
            } else if command == "palette-follow" {
                store.chooseTheme(nil, menu: true)
            } else if command.hasPrefix("palette-menu-"), let choice = MonitorTheme(rawValue: String(command.dropFirst("palette-menu-".count))) {
                store.chooseTheme(choice, menu: true)
            } else if command.hasPrefix("palette-"), let choice = MonitorTheme(rawValue: String(command.dropFirst("palette-".count))) {
                store.chooseTheme(choice, menu: false)
            } else if command.hasPrefix("show-"), let module = DisplayModule(rawValue: String(command.dropFirst(5))) {
                setModule(module, enabled: true)
            } else if command.hasPrefix("hide-"), let module = DisplayModule(rawValue: String(command.dropFirst(5))) {
                setModule(module, enabled: false)
            } else { qa.control(command) }
        }
    }
}
