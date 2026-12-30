import Darwin
import Foundation

public struct Stamp: Sendable {
    public let monoNS: UInt64
    public let wall: Date
    public init(_ monoNS: UInt64, wall: Date = Date()) { self.monoNS = monoNS; self.wall = wall }
    public static var now: Stamp { Stamp(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) }
}

public struct Origin: Sendable {
    public let session: UUID
    public let epoch, readID: UInt64
    public let at: Stamp
    public init(session: UUID, epoch: UInt64, readID: UInt64, at: Stamp) {
        self.session = session; self.epoch = epoch; self.readID = readID; self.at = at
    }
}

public enum Reason: String, Error, Sendable {
    case denied, io, timeout, invalid, ambiguousMapping, counterReset, expired
}
public enum Reading<T: Sendable>: Sendable {
    case warming, value(T, Origin), unavailable(Reason, Stamp), noActiveLink(Stamp), interrupted
    public var origin: Origin? { if case let .value(_, origin) = self { return origin }; return nil }
    public var value: T? { if case let .value(value, _) = self { return value }; return nil }
}

// Percent uses 100 × numerator / denominator. Rate uses 10^9 × bytes / nanoseconds.
public struct Fraction: Sendable {
    public let numerator, denominator: UInt64
    public let multiplier: UInt64
    public let previousReadID: UInt64?
    public init(_ numerator: UInt64, over denominator: UInt64, times multiplier: UInt64, previous: UInt64? = nil) {
        precondition(denominator > 0)
        self.numerator = numerator; self.denominator = denominator
        self.multiplier = multiplier; self.previousReadID = previous
    }
    public var decimal: Decimal { Decimal(numerator) * Decimal(multiplier) / Decimal(denominator) }
}
public struct Capacity: Sendable {
    public let totalB, usedB, availableB: UInt64
}
public struct DirectionCounters: Sendable {
    public let incoming, outgoing: Result<UInt64, Reason>
    public init(_ incoming: Result<UInt64, Reason>, _ outgoing: Result<UInt64, Reason>) {
        self.incoming = incoming; self.outgoing = outgoing
    }
}
public struct RawCPU: Sendable {
    public let user, system, idle, nice: UInt64
    public init(_ user: UInt64, _ system: UInt64, _ idle: UInt64, _ nice: UInt64) {
        self.user = user; self.system = system; self.idle = idle; self.nice = nice
    }
}
public struct Pages: Sendable {
    public let free, inactive, bytes: UInt64
    public init(free: UInt64, inactive: UInt64, bytes: UInt64) {
        self.free = free; self.inactive = inactive; self.bytes = bytes
    }
}
public struct RawVM: Sendable {
    public let totalB: Result<UInt64, Reason>
    public let pages: Result<Pages, Reason>
    public init(totalB: Result<UInt64, Reason>, pages: Result<Pages, Reason>) {
        self.totalB = totalB; self.pages = pages
    }
}
public struct RawCapacity: Sendable {
    public let containerToken, totalB, unallocatedB: UInt64
    public init(token: UInt64, total: UInt64, free: UInt64) {
        containerToken = token; totalB = total; unallocatedB = free
    }
}
public struct RawDisk: Sendable {
    public let wholeToken, driverToken: UInt64
    public let bytes: DirectionCounters
    public init(whole: UInt64, driver: UInt64, bytes: DirectionCounters) {
        wholeToken = whole; driverToken = driver; self.bytes = bytes
    }
}
public typealias RawLinks = [UInt64: DirectionCounters]
public enum SourceKind: String, CaseIterable, Sendable { case cpu, memory, disk, links, capacity, topology }
public enum RawValue: Sendable {
    case topology, cpu(RawCPU), memory(RawVM), disk(RawDisk), links(RawLinks), capacity(RawCapacity)
}
public struct SourceReply: Sendable {
    public let kind: SourceKind
    public let origin: Origin
    public let result: Result<RawValue, Reason>
    public init(_ kind: SourceKind, _ origin: Origin, _ result: Result<RawValue, Reason>) {
        self.kind = kind; self.origin = origin; self.result = result
    }
}
public enum Series: String, CaseIterable, Sendable { case cpu, memory, diskRead, diskWrite, netRx, netTx }
public struct Point: Sendable {
    public let timeNS, sequence, segment: UInt64
    public let raw: Fraction?
}
public struct HistoryWindow: Sendable {
    public let series: [Series: [Point]]
}
public struct MetricSnapshot: Sendable {
    public let session: UUID
    public let epoch, sequence: UInt64
    public let published: Stamp
    public let cpuPct, memoryPct, diskRead, diskWrite, netRx, netTx: Reading<Fraction>
    public let memoryUsedB, memoryTotalB: Reading<UInt64>
    public let capacity: Reading<Capacity>
    public let history: HistoryWindow
}
