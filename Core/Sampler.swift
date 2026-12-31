import Foundation

public struct SamplingClock: Sendable {
    public let now: @Sendable () -> Stamp
    public let sleepUntil: @Sendable (UInt64) async throws -> Void
    public init(now: @escaping @Sendable () -> Stamp, sleepUntil: @escaping @Sendable (UInt64) async throws -> Void) {
        self.now = now; self.sleepUntil = sleepUntil
    }
    public static let continuous = SamplingClock(now: { .now }, sleepUntil: { deadline in
        let now = Stamp.now.monoNS
        if now < deadline { try await Task.sleep(nanoseconds: deadline - now) }
    })
}
public final class ReadRequest: @unchecked Sendable {
    public let session: UUID
    public let epoch, requestID, startNS, deadlineNS: UInt64
    public let kind: SourceKind
    private let lock = NSLock()
    private var cancelled = false
    init(_ kind: SourceKind, _ session: UUID, _ epoch: UInt64, _ id: UInt64, _ start: UInt64, _ deadline: UInt64) {
        self.kind = kind; self.session = session; self.epoch = epoch; requestID = id; startNS = start; deadlineNS = deadline
    }
    public var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
    public func reply(_ result: Result<RawValue, Reason>, at: Stamp) -> SourceReply {
        SourceReply(kind, Origin(session: session, epoch: epoch, readID: requestID, at: at), result)
    }
}
public protocol MetricSource: Sendable {
    // Called off the actor on one serial worker per source. Only reset may run concurrently.
    func read(_ request: ReadRequest) -> SourceReply
    func reset()
}
public enum Observation: Sendable {
    case endpoint(SourceReply), published(MetricSnapshot), attempted(SourceKind, UInt64, Stamp), busy(SourceKind, Stamp)
}
public actor Sampler {
    public let session = UUID()
    private let source: any MetricSource
    private let clock: SamplingClock
    private let observe: (@Sendable (Observation) -> Void)?
    private let workers: [SourceKind: DispatchQueue]
    private var requests: [SourceKind: ReadRequest] = [:]
    private var replies: [SourceKind: SourceReply] = [:]
    private var currentIDs: [SourceKind: UInt64] = [:]
    private var subscriptions: [UUID: AsyncStream<MetricSnapshot>.Continuation] = [:]
    private var metrics = Metrics()
    private var last: MetricSnapshot?
    private var runner: Task<Void, Never>?
    private var epoch: UInt64 = 0, sequence: UInt64 = 0, nextID: UInt64 = 0
    private var nextTopologyNS: UInt64 = 0
    private var nextCapacityNS: UInt64 = 0
    private var capacityVisible = true
    private var sleeping = false, terminated = false

    public init(source: any MetricSource = LocalMetricSource(), clock: SamplingClock = .continuous,
                observe: (@Sendable (Observation) -> Void)? = nil) {
        self.source = source; self.clock = clock; self.observe = observe
        workers = Dictionary(uniqueKeysWithValues: SourceKind.allCases.map {
            ($0, DispatchQueue(label: "PerformanceStatus.read." + $0.rawValue, qos: .utility))
        })
    }
    public func updates() -> AsyncStream<MetricSnapshot> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { stream in
            guard !terminated else { stream.finish(); return }
            subscriptions[id] = stream
            if let last { stream.yield(last) }
            stream.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        }
    }
    /// Disk throughput has its own baseline. Container capacity has no
    /// history and is only displayed in the dashboard and open popover.
    public func setCapacityVisible(_ visible: Bool) {
        guard capacityVisible != visible, !terminated else { return }
        capacityVisible = visible
        guard visible, !sleeping, runner != nil else { return }
        let now = clock.now().monoNS
        if now >= nextCapacityNS, requests[.capacity] == nil, replies[.capacity] == nil {
            launch(.capacity, start: now)
            nextCapacityNS = now + 5_000_000_000
        }
    }

    private func unsubscribe(_ id: UUID) { subscriptions[id] = nil }
    public func start() {
        guard runner == nil, !terminated, !sleeping else { return }
        let generation = epoch
        runner = Task { [weak self] in await self?.run(generation) }
    }
    private func invalidate() {
        epoch &+= 1
        runner?.cancel(); runner = nil
        for request in requests.values { request.cancel() }
        // Physically running work retains its slot until its own completion.
        replies.removeAll(); currentIDs.removeAll(); metrics.reset(); nextTopologyNS = 0; nextCapacityNS = 0
        source.reset()
    }
    public func willSleep() {
        guard !sleeping, !terminated else { return }
        sleeping = true; invalidate(); publish(clock.now())
    }
    public func didWake() {
        guard !terminated else { return }
        guard sleeping || runner == nil else { return }
        sleeping = false; invalidate(); publish(clock.now()); start()
    }
    public func stop() async {
        if !terminated {
            terminated = true; invalidate()
            for stream in subscriptions.values { stream.finish() }
            subscriptions.removeAll(); last = nil; metrics = Metrics()
        }
        // Local child workers observe cancellation within their 20 ms poll.
        // Keep UX termination bounded even for an unresponsive injected source.
        let limit = ContinuousClock.now + .milliseconds(1200)
        while !requests.isEmpty && ContinuousClock.now < limit {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
    private func launch(_ kind: SourceKind, start: UInt64) {
        let slow = kind == .capacity || kind == .topology
        guard requests[kind] == nil else { observe?(.busy(kind, clock.now())); return }
        nextID &+= 1
        let request = ReadRequest(kind, session, epoch, nextID, start, start + (slow ? 2_000_000_000 : 700_000_000))
        currentIDs[kind] = nextID; requests[kind] = request
        observe?(.attempted(kind, nextID, clock.now()))
        workers[kind]!.async { [source, weak self] in
            let result = autoreleasepool { source.read(request) }
            Task { await self?.receive(result, for: request) }
        }
    }
    func receive(_ reply: SourceReply, for request: ReadRequest) {
        let kind = request.kind
        guard requests[kind] === request else { return }
        requests[kind] = nil
        guard !terminated, !request.isCancelled, request.epoch == epoch, currentIDs[kind] == request.requestID else { return }
        let received = clock.now()
        guard received.monoNS <= request.deadlineNS else {
            replies[kind] = request.reply(.failure(.timeout), at: received); return
        }
        guard reply.kind == kind, reply.origin.session == session, reply.origin.epoch == epoch,
              reply.origin.readID == request.requestID, reply.origin.at.monoNS >= request.startNS,
              reply.origin.at.monoNS <= received.monoNS else {
            replies[kind] = request.reply(.failure(.invalid), at: received); return
        }
        observe?(.endpoint(reply))
        replies[kind] = reply
    }
    private func flush(_ time: Stamp) {
        for kind in SourceKind.allCases {
            if let reply = replies.removeValue(forKey: kind) {
                metrics.accept(reply); currentIDs[kind] = nil
            } else if let request = requests[kind], time.monoNS >= request.deadlineNS, request.epoch == epoch {
                request.cancel(); currentIDs[kind] = nil
                metrics.fail(kind, .timeout, time)
            }
        }
    }
    private func publish(_ time: Stamp) {
        if !capacityVisible, let origin = metrics.capacity.origin,
           time.monoNS >= origin.at.monoNS, time.monoNS - origin.at.monoNS >= 10_000_000_000 {
            metrics.capacity = .warming
        }
        sequence &+= 1
        let snapshot = metrics.snapshot(session, epoch, sequence, time)
        last = snapshot; observe?(.published(snapshot))
        for stream in subscriptions.values { stream.yield(snapshot) }
    }
    private func run(_ generation: UInt64) async {
        var tick = clock.now().monoNS
        do {
            while !Task.isCancelled, epoch == generation {
                let start = clock.now()
                if let last, start.monoNS > last.published.monoNS,
                   start.monoNS - last.published.monoNS > 3_000_000_000 {
                    invalidate(); publish(start); self.start(); return
                }
                flush(start)
                for kind: SourceKind in [.cpu, .memory, .disk, .links] { launch(kind, start: start.monoNS) }
                if capacityVisible && start.monoNS >= nextCapacityNS {
                    launch(.capacity, start: start.monoNS)
                    nextCapacityNS = tick + 5_000_000_000
                }
                if start.monoNS >= nextTopologyNS {
                    launch(.topology, start: start.monoNS)
                    nextTopologyNS = tick + 5_000_000_000
                }
                try await clock.sleepUntil(start.monoNS + 700_000_000)
                guard !Task.isCancelled, epoch == generation else { return }
                let now = clock.now()
                if let last, now.monoNS > last.published.monoNS, now.monoNS - last.published.monoNS > 3_000_000_000 {
                    invalidate(); publish(now); self.start(); return
                }
                flush(now); publish(now)
                tick += 1_000_000_000
                if tick <= now.monoNS { tick = now.monoNS + 1_000_000_000 }
                try await clock.sleepUntil(tick)
            }
        } catch { /* Cancellation ends only the generation which owns this loop. */ }
    }
}
