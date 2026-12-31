import AppKit
import Darwin
import Foundation
import PerformanceStatusCore

/// 只接受显式 QA 启动并由宿主继承的匿名管道。
final class QAChannel: @unchecked Sendable {
    private let fixture: QASource
    private let gate = PublicationGate()
    private let outputLock = NSLock()
    private var pending: Data?
    private var dropped = 0
    private let version = Bundle.main.object(forInfoDictionaryKey: "PSBuildSourceID") as? String
        ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "local"
    private var aliases: [String: [UInt64: Int]] = [:]
    private let lightweight: Bool
    @MainActor var registrationFails = false
    @MainActor var receiptFails = false

    private init(fixtures: Bool, lightweight: Bool) {
        fixture = QASource(fixtures: fixtures)
        self.lightweight = lightweight
    }

    static func connect() -> QAChannel? {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--qa") else { return nil }
        var input = stat(), output = stat()
        guard fstat(STDIN_FILENO, &input) == 0, input.st_mode & S_IFMT == S_IFIFO,
              fstat(STDOUT_FILENO, &output) == 0, output.st_mode & S_IFMT == S_IFIFO,
              fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1) != -1,
              fcntl(STDOUT_FILENO, F_SETFL, O_NONBLOCK) != -1 else { return nil }
        return QAChannel(fixtures: args.contains("--fixtures"), lightweight: args.contains("--usage-only"))
    }

    func makeSampler() -> Sampler {
        if lightweight { return Sampler() }
        let clock = SamplingClock(now: { .now }, sleepUntil: { [gate] deadline in
            try await SamplingClock.continuous.sleepUntil(deadline)
            while gate.frozen {
                try await Task.sleep(for: .milliseconds(20))
            }
        })
        return Sampler(source: fixture, clock: clock) { [weak self] in self?.observe($0) }
    }

    @MainActor func listen(_ handle: @escaping @MainActor @Sendable (String) -> Void) {
        // 每条命令最多 128 字节，使用单个后台读取任务，不阻塞窗口或采样。
        DispatchQueue(label: "PerformanceStatus.QA.input", qos: .utility).async {
            var buffer: [UInt8] = []
            var overflow = false
            var byte: UInt8 = 0
            while read(STDIN_FILENO, &byte, 1) == 1 {
                if byte == 10 {
                    if !overflow, let command = String(bytes: buffer, encoding: .utf8) {
                        DispatchQueue.main.async { handle(command) }
                    }
                    buffer.removeAll(keepingCapacity: true)
                    overflow = false
                } else if buffer.count < 128 {
                    buffer.append(byte)
                } else {
                    overflow = true
                }
            }
        }
        emit(["event": "qaReady", "fixture": fixture.fixtures, "lightweight": lightweight])
    }

    func control(_ command: String) {
        guard !lightweight else { return }
        switch command {
        case "freeze": gate.set(true)
        case "unfreeze": gate.set(false)
        default: fixture.control(command)
        }
        emit(["event": "control", "command": command, "timeNS": Stamp.now.monoNS])
    }

    func reportUsage() {
        guard let usage = try? ProcessUsage.capture() else { return }
        emit(["event": "usage", "timeNS": usage.stamp.monoNS, "ownCPU": usage.ownCPUSeconds,
              "childCPU": usage.reapedChildCPUSeconds, "footprintB": usage.physicalFootprintB])
    }

    @MainActor func reportAdditional(_ metrics: AdditionalMetrics) {
        func state<T>(_ value: ExtraReading<T>) -> String {
            switch value {
            case .value: "value"
            case .loading: "loading"
            case .unavailable: "unavailable"
            }
        }
        var row: [String: Any] = ["event": "extras", "swap": state(metrics.swap), "battery": state(metrics.battery),
                                  "processes": state(metrics.processes)]
        if case .value(let usage) = metrics.swap {
            row["swapUsedBytes"] = usage.usedBytes
            row["swapTotalBytes"] = usage.totalBytes
        }
        if case .value(let battery) = metrics.battery {
            row["hasBattery"] = battery.hasBattery
            row["batteryPercent"] = battery.percent
            row["charging"] = battery.charging
            row["powerSource"] = battery.source
        }
        if case .value(let processes) = metrics.processes {
            row["processCount"] = processes.count
            row["cpuPercent"] = processes.map(\.cpuPercent)
        }
        emit(row)
    }

    func emit(_ record: [String: Any]) {
        outputLock.withLock {
            if let previous = pending {
                pending = unwritten(previous)
                if pending != nil { dropped += 1; return }
            }
            var tagged = record
            tagged["version"] = version
            tagged["dropped"] = dropped
            guard var data = try? JSONSerialization.data(withJSONObject: tagged), data.count < 32_768 else { return }
            data.append(10)
            pending = unwritten(data)
        }
    }

    private func unwritten(_ data: Data) -> Data? {
        let count = data.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress, $0.count) }
        guard count >= 0 else { return errno == EAGAIN || errno == EINTR ? data : nil }
        return count < data.count ? Data(data.dropFirst(count)) : nil
    }

    @MainActor func presentation(_ frame: DisplayFrame, at time: UInt64, surface: String, fields: [Field]) {
        guard !lightweight else { return }
        let optional = Optional(frame)
        let values = Dictionary(uniqueKeysWithValues: fields.map {
            ($0.rawValue, ["text": surface == "status" && frame.fields[$0]?.currentUnit.isEmpty == true
                                ? frame.fields[$0]?.currentText ?? "采样中" : optional.text($0, compact: surface == "status"),
                           "unit": frame.fields[$0]?.currentUnit ?? "", "spoken": optional.spoken($0)])
        })
        emit(["event": "present", "timeNS": Stamp.now.monoNS, "projectionNS": time, "sequence": frame.sequence, "surface": surface,
              "fields": values, "chartUnits": Dictionary(uniqueKeysWithValues: frame.charts.map { ($0.key.rawValue, $0.value.chartUnit) }),
              "capacityNote": optional.capacityNote])
    }

    // observe 在唯一采样 actor 上串行调用，别名不保存系统标识。
    private func alias(_ kind: String, _ token: UInt64) -> Int {
        if let existing = aliases[kind]?[token] { return existing }
        let next = (aliases[kind]?.count ?? 0) + 1
        aliases[kind, default: [:]][token] = next
        return next
    }

    private func observe(_ event: Observation) {
        switch event {
        case let .attempted(kind, id, time):
            emit(["event": "attempt", "source": kind.rawValue, "readID": id, "timeNS": time.monoNS])
        case let .busy(kind, time):
            emit(["event": "busy", "source": kind.rawValue, "timeNS": time.monoNS])
        case let .endpoint(reply):
            var record: [String: Any] = ["event": "endpoint", "source": reply.kind.rawValue,
                "session": reply.origin.session.uuidString, "epoch": reply.origin.epoch,
                "readID": reply.origin.readID, "timeNS": reply.origin.at.monoNS]
            switch reply.result {
            case let .failure(reason): record["error"] = reason.rawValue
            case let .success(raw):
                switch raw {
                case .topology: break
                case let .cpu(v):
                    record["ticks"] = ["user": v.user, "system": v.system, "idle": v.idle, "nice": v.nice]
                case let .memory(v):
                    record["totalB"] = number(v.totalB)
                    if case let .success(p) = v.pages { record["pages"] = ["free": p.free, "inactive": p.inactive, "bytes": p.bytes] }
                    else if case let .failure(reason) = v.pages { record["pagesError"] = reason.rawValue }
                case let .capacity(v):
                    record["capacity"] = ["totalB": v.totalB, "unallocatedB": v.unallocatedB]
                    record["container"] = alias("container", v.containerToken)
                case let .disk(v):
                    record["whole"] = alias("whole", v.wholeToken)
                    record["driver"] = alias("driver", v.driverToken)
                    record["bytes"] = counters(v.bytes)
                case let .links(v):
                    record["links"] = v.keys.sorted().map { token in
                        ["interface": alias("link", token), "bytes": counters(v[token]!)] as [String: Any]
                    }
                }
            }
            emit(record)
        case let .published(s):
            let streams = ["cpu": s.cpuPct, "memory": s.memoryPct, "diskRead": s.diskRead,
                           "diskWrite": s.diskWrite, "netRx": s.netRx, "netTx": s.netTx]
            let fractions = streams.mapValues { reading -> [String: Any] in
                var record = readingRecord(reading)
                if let f = reading.value {
                    record["fraction"] = ["numerator": f.numerator, "denominator": f.denominator, "multiplier": f.multiplier]
                    if let previous = f.previousReadID { record["previousReadID"] = previous }
                }
                return record
            }
            emit(["event": "publish", "session": s.session.uuidString, "epoch": s.epoch, "sequence": s.sequence,
                  "timeNS": s.published.monoNS, "fractions": fractions, "capacity": readingRecord(s.capacity),
                  "memoryUsed": readingRecord(s.memoryUsedB), "memoryTotal": readingRecord(s.memoryTotalB)])
        }
    }

    private func readingRecord<T>(_ reading: Reading<T>) -> [String: Any] {
        switch reading {
        case let .value(_, origin): return ["state": "value", "readID": origin.readID, "timeNS": origin.at.monoNS]
        case .warming: return ["state": "warming"]
        case .interrupted: return ["state": "interrupted"]
        case .noActiveLink: return ["state": "noActiveLink"]
        case let .unavailable(reason, _): return ["state": "unavailable", "reason": reason.rawValue]
        }
    }

    private func number(_ value: Result<UInt64, Reason>) -> Any {
        switch value {
        case let .success(n): return n
        case let .failure(reason): return reason.rawValue
        }
    }

    private func counters(_ value: DirectionCounters) -> [String: Any] {
        ["incoming": number(value.incoming), "outgoing": number(value.outgoing)]
    }
}

private final class PublicationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    var frozen: Bool { lock.withLock { held } }
    func set(_ value: Bool) { lock.withLock { held = value } }
}

private final class QASource: MetricSource, @unchecked Sendable {
    let fixtures: Bool
    private let local = LocalMetricSource()
    private let lock = NSLock()
    private var capacityMode = "capacity-normal"
    private var mode = "values-long"
    private var ticks: UInt64 = 0
    private var previous: [SourceKind: UInt64] = [:]
    private var counters: [SourceKind: (UInt64, UInt64)] = [:]
    private var count: [SourceKind: Int] = [:]
    private var linkIdentity: UInt64 = 1

    init(fixtures: Bool) { self.fixtures = fixtures }

    func control(_ command: String) {
        lock.withLock {
            if ["capacity-hang", "capacity-timeout", "capacity-error", "capacity-normal"].contains(command) {
                capacityMode = command
            } else if ["values-long", "values-zero", "links-empty", "values-denied", "disk-read-error", "values-mixed", "links-change"].contains(command) {
                mode = command
                if command == "links-change" { linkIdentity += 1 }
            }
        }
    }

    func read(_ request: ReadRequest) -> SourceReply {
        let kind = request.kind
        let cap = lock.withLock { capacityMode }
        if kind == .capacity {
            if cap == "capacity-error" { return request.reply(.failure(.denied), at: .now) }
            if cap == "capacity-hang" {
                let limit = ContinuousClock.now + .seconds(35)
                while lock.withLock({ capacityMode == "capacity-hang" }) && ContinuousClock.now < limit {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                // 已过期回复用于核对不能恢复旧值。
                return request.reply(.success(.capacity(RawCapacity(token: 99, total: 9, free: 4))), at: .now)
            }
            if cap == "capacity-timeout" {
                while !request.isCancelled { Thread.sleep(forTimeInterval: 0.02) }
                return request.reply(.failure(.timeout), at: .now)
            }
        }
        guard fixtures else { return local.read(request) }
        return lock.withLock {
            let stamp = Stamp.now
            count[kind, default: 0] += 1
            if mode == "values-denied" { return request.reply(.failure(.denied), at: stamp) }
            let zero = mode == "values-zero"
            let raw: RawValue
            switch kind {
            case .cpu:
                if !zero { ticks += 100 }
                raw = .cpu(RawCPU(ticks, 0, zero ? UInt64(count[kind] ?? 0) : 0, 0))
            case .memory:
                raw = .memory(RawVM(totalB: .success(256 << 30),
                                    pages: .success(Pages(free: 128 << 18, inactive: 128 << 18, bytes: 4096))))
            case .capacity: raw = .capacity(RawCapacity(token: 1, total: 13_339_990_000_000, free: 12_340_000_000_000))
            case .topology: raw = .topology
            case .disk, .links:
                let elapsed = Double(stamp.monoNS - (previous[kind] ?? stamp.monoNS)) / 1_000_000_000
                previous[kind] = stamp.monoNS
                let old = counters[kind] ?? (0, 0)
                let incoming = old.0 + (zero ? 0 : UInt64(elapsed * 999_990_000))
                let outgoingRate: Double = mode == "values-mixed" && (count[kind] ?? 0).isMultiple(of: 2) ? 73_000 : 12_340_000_000
                let outgoing = old.1 + (zero ? 0 : UInt64(elapsed * outgoingRate))
                counters[kind] = (incoming, outgoing)
                let bytes = DirectionCounters(kind == .disk && mode == "disk-read-error" ? .failure(.io) : .success(incoming), .success(outgoing))
                raw = kind == .disk ? .disk(RawDisk(whole: 1, driver: 1, bytes: bytes))
                    : .links(mode == "links-empty" ? [:] : [linkIdentity: bytes])
            }
            return request.reply(.success(raw), at: stamp)
        }
    }

    func reset() { local.reset() }
}

/// Captures the application's own mounted views when a QA host requests evidence.
@MainActor
enum MenuBarEvidence {
    static func capture(status: NSStatusItem?, strip: ReadoutPanel?, details: NSPopover?, window: NSWindow, settings: NSWindow?, qa: QAChannel) {
        guard let path = ProcessInfo.processInfo.environment["PS_QA_CAPTURE_DIRECTORY"],
              !path.isEmpty, let button = status?.button, button.window != nil else {
            qa.emit(["event": "captureFailed", "reason": "缺少输出目录或状态按钮"])
            return
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let appearance = window.effectiveAppearance
        let theme = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? "dark" : "light"
        let previous = button.appearance
        defer { button.appearance = previous }
        button.appearance = NSApp.appearance
        do {
            try write(button, to: directory.appendingPathComponent("status-\(theme).png"))
            if let strip, strip.isVisible, let view = strip.contentView {
                try write(view, to: directory.appendingPathComponent("strip-\(theme).png"))
            }
            if window.isVisible, let content = window.contentView {
                try write(content, to: directory.appendingPathComponent("window-\(theme).png"))
            }
            if let settings, settings.isVisible, let content = settings.contentView {
                try write(content, to: directory.appendingPathComponent("settings-\(theme).png"))
            }
            if let view = details?.contentViewController?.view, details?.isShown == true {
                try write(view, to: directory.appendingPathComponent("detail-\(theme).png"))
            }
            qa.emit(["event": "capturedStatus", "theme": theme, "mainVisible": window.isVisible,
                     "statusWindow": button.window?.windowNumber ?? 0, "width": button.bounds.width])
        } catch {
            qa.emit(["event": "captureFailed", "reason": error.localizedDescription])
        }
    }

    private static func write(_ view: NSView, to url: URL) throws {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: bitmap)
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: url, options: .atomic)
    }
}
