import AppKit
import PerformanceStatusCore

// A cell represents one value. Disk and network directions can be selected independently.
enum ReadoutItem: String, CaseIterable, Codable {
    case cpu, memory, diskRead, diskWrite, netRx, netTx

    var group: ChartGroup {
        switch self {
        case .cpu: .cpu
        case .memory: .memory
        case .diskRead, .diskWrite: .disk
        case .netRx, .netTx: .network
        }
    }
    var field: Field {
        switch self {
        case .cpu: .cpu
        case .memory: .memoryPct
        case .diskRead: .diskRead
        case .diskWrite: .diskWrite
        case .netRx: .netRx
        case .netTx: .netTx
        }
    }
    var label: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "内存"
        case .diskRead: "读"
        case .diskWrite: "写"
        case .netRx: "收"
        case .netTx: "发"
        }
    }
    var name: String {
        switch self {
        case .cpu, .memory: label
        case .diskRead: "磁盘读取"
        case .diskWrite: "磁盘写入"
        case .netRx: "网络接收"
        case .netTx: "网络发送"
        }
    }
    var series: Series {
        switch self {
        case .cpu: .cpu
        case .memory: .memory
        case .diskRead: .diskRead
        case .diskWrite: .diskWrite
        case .netRx: .netRx
        case .netTx: .netTx
        }
    }
    var isRate: Bool { group == .disk || group == .network }
    var secondary: Bool { self == .diskWrite || self == .netTx }
}


struct ReadoutStyle: Codable, Equatable {
    enum Location: String, Codable, CaseIterable {
        case menu, floating, both, icon
        var title: String {
            switch self {
            case .menu: "菜单栏"
            case .floating: "常驻浮条"
            case .both: "两处显示"
            case .icon: "仅图标"
            }
        }
        var showsStrip: Bool { self == .floating || self == .both }
        var showsNumbers: Bool { self == .menu || self == .both }
    }
    enum Layout: String, Codable, CaseIterable { case compact, inline, custom }
    enum Size: String, Codable, CaseIterable {
        case small, regular, large
        var title: String {
            switch self { case .small: "小"; case .regular: "标准"; case .large: "大" }
        }
        var offset: CGFloat {
            switch self { case .small: -1; case .regular: 0; case .large: 1 }
        }
    }
    enum Icons: String, Codable, CaseIterable { case color, mono, text }
    enum Side: String, Codable, CaseIterable { case left, right }
    enum Corner: String, Codable, CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        var title: String {
            switch self {
            case .topLeft: "左上"
            case .topRight: "右上"
            case .bottomLeft: "左下"
            case .bottomRight: "右下"
            }
        }
        var point: CGPoint {
            CGPoint(x: self == .topLeft || self == .bottomLeft ? 0 : 1,
                    y: self == .topLeft || self == .topRight ? 1 : 0)
        }
    }
    var location: Location = .menu
    var layout: Layout = .compact
    // Optional keys let pre-grid preferences decode unchanged.
    var slots: [ReadoutItem]?
    var columns: Int?
    var size: Size = .regular

    func columnCount(_ count: Int, floating: Bool) -> Int {
        guard count > 0 else { return 0 }
        let minimum = floating ? 1 : (count + 1) / 2
        return max(minimum, min(columns ?? (count > 3 ? (count + 1) / 2 : count), count))
    }
    var icons: Icons = .color
    var side: Side = .left
    var corner: Corner = .topRight
    var customPoint: CGPoint?
    var displayID: UInt32?
    var folded = false

    func fontSize(single: Bool, floating: Bool) -> CGFloat {
        if floating { return 14 + size.offset * 2 }
        return single ? 13 + size.offset * 2 : 10 + size.offset
    }

    mutating func place(_ preset: Corner) {
        corner = preset
        customPoint = nil
        displayID = nil
    }
}

@MainActor
private final class Grip: NSView {
    private var offset = CGPoint.zero
    var dropped: ((NSPoint) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.secondaryLabelColor.setFill()
        for x in [-2, 2] {
            for y in [-4, 0, 4] {
                NSBezierPath(ovalIn: NSRect(x: bounds.midX + CGFloat(x) - 1, y: bounds.midY + CGFloat(y) - 1,
                                            width: 2, height: 2)).fill()
            }
        }
    }
    override func mouseDown(with event: NSEvent) {
        offset = event.locationInWindow
    }
    override func mouseDragged(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        window?.setFrameOrigin(NSPoint(x: p.x - offset.x, y: p.y - offset.y))
    }
    override func mouseUp(with event: NSEvent) {
        dropped?(NSEvent.mouseLocation)
    }
}

@MainActor
final class ReadoutPanel: NSPanel {
    let readout = NSButton()
    private let grip = Grip()
    private let fold = NSButton()
    private var style = ReadoutStyle()
    var onDrop: ((CGPoint, UInt32?) -> Void)?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(owner: AnyObject, open: Selector, collapse: Selector) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 120, height: 44),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let surface = NSVisualEffectView()
        surface.material = .popover
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 12
        surface.layer?.masksToBounds = true
        contentView = surface
        for button in [readout, fold] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.target = owner
            button.setButtonType(.momentaryChange)
            surface.addSubview(button)
        }
        readout.action = open
        fold.action = collapse
        grip.toolTip = "拖动浮条，松开后记住位置"
        grip.dropped = { [weak self] p in self?.rememberDrop(p) }
        surface.addSubview(grip)
    }

    private static func id(_ screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
    private func bounds(on screen: NSScreen) -> NSRect {
        let screenFrame = screen.visibleFrame.insetBy(dx: 10, dy: 10)
        return NSRect(origin: screenFrame.origin, size: NSSize(width: max(0, screenFrame.width - frame.width),
                                                              height: max(0, screenFrame.height - frame.height)))
    }
    private func rememberDrop(_ pointer: NSPoint) {
        guard let target = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? screen ?? NSScreen.main else { return }
        let area = bounds(on: target)
        let x = (frame.minX - area.minX) / max(1, area.width)
        let y = (frame.minY - area.minY) / max(1, area.height)
        onDrop?(CGPoint(x: min(1,max(0,x)), y: min(1,max(0,y))), Self.id(target))
    }
    func reposition() {
        guard let target = NSScreen.screens.first(where: { Self.id($0) == style.displayID }) ?? NSScreen.screens.first else { return }
        let area = bounds(on: target)
        let point = style.customPoint ?? style.corner.point
        setFrameOrigin(NSPoint(x: round(area.minX + area.width * min(1,max(0,point.x))),
                               y: round(area.minY + area.height * min(1,max(0,point.y)))))
    }

    func update(_ image: NSImage?, style next: ReadoutStyle, title: String, spoken: String) {
        let changed = style != next
        style = next
        let folded = next.folded
        let size = folded ? NSSize(width: 48, height: 32) :
            NSSize(width: (image?.size.width ?? 28) + 52, height: (image?.size.height ?? 22) + 12)
        if frame.size != size || changed || !isVisible {
            setContentSize(size)
            grip.frame = NSRect(x: 0, y: 0, width: 20, height: size.height)
            readout.frame = NSRect(x: 20, y: 0, width: max(0, size.width-48), height: size.height)
            readout.isHidden = folded
            fold.frame = NSRect(x: size.width-28, y: 0, width: 26, height: size.height)
            fold.image = NSImage(systemSymbolName: folded ? "chevron.left" : "chevron.right", accessibilityDescription: nil)
            let action = folded ? "展开浮条" : "收起浮条"
            fold.toolTip = action
            fold.setAccessibilityLabel(action)
            reposition()
        }
        if !folded {
            readout.image = image
            readout.toolTip = title
            readout.setAccessibilityLabel(spoken)
        } else if readout.image != nil {
            readout.image = nil
        }
        if !isVisible { orderFrontRegardless() }
    }
}
