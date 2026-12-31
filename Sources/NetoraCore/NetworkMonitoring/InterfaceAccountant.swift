import Foundation

public struct InterfaceDelta: Equatable, Sendable {
    public var name: String
    public var role: InterfaceRole
    public var rxBytes: UInt64
    public var txBytes: UInt64
    public var counterEvent: CounterEvent

    public enum CounterEvent: String, Equatable, Sendable {
        case normal, wrapped, reset, newInterface
    }
}

public struct AccountingResult: Equatable, Sendable {
    public var timestamp: Date
    public var elapsed: TimeInterval
    public var interfaces: [InterfaceDelta]
    /// True when this delta spans a period NETORA did not observe sample-by-sample
    /// (app restart within the same boot, sleep/wake, missed samples). The bytes are real
    /// OS-measured traffic, but *when* and *on which network* they happened is approximate.
    public var isDiscontinuous: Bool
    /// True when at least one reading between the previous good reading and this one failed. The bytes are exact
    /// (the counters are cumulative) and `elapsed` runs from the last good reading, but NETORA did not watch this
    /// interval sample by sample, so it is not credited as monitored time.
    public var spansFailedRead: Bool = false
    /// Interfaces whose delta was rejected as physically implausible.
    public var rejected: [String]

    public var countedRx: UInt64 { interfaces.filter { $0.role.isCounted }.reduce(0) { $0 + $1.rxBytes } }
    public var countedTx: UInt64 { interfaces.filter { $0.role.isCounted }.reduce(0) { $0 + $1.txBytes } }
    public var tunnelRx: UInt64 { interfaces.filter { $0.role == .tunnel }.reduce(0) { $0 + $1.rxBytes } }
    public var tunnelTx: UInt64 { interfaces.filter { $0.role == .tunnel }.reduce(0) { $0 + $1.txBytes } }
}

/// Layer 1 of NETORA's accounting: converts successive OS counter readings into byte deltas.
///
/// Guarantees:
/// * Only `physical` interfaces contribute to totals (VPN tunnels, loopback, AWDL, bridges excluded),
///   so VPN traffic is never counted twice.
/// * Counter resets, 32/64-bit wraps and newly created interfaces are handled explicitly.
/// * The first reading is a baseline: traffic from before monitoring started is never claimed.
/// * Implausible jumps are rejected instead of corrupting history.
public final class InterfaceAccountant {
    public private(set) var previous: [String: InterfaceSnapshot] = [:]
    public private(set) var lastSampleTime: Date?
    private var pendingDiscontinuity = false
    private var pendingFailedRead = false
    private let plausibility: PlausibilityGuard
    /// Elapsed time above which a sample is considered to span a gap.
    public var gapThreshold: TimeInterval

    public init(plausibility: PlausibilityGuard = PlausibilityGuard(), gapThreshold: TimeInterval = 30) {
        self.plausibility = plausibility
        self.gapThreshold = gapThreshold
    }

    public var hasBaseline: Bool { lastSampleTime != nil }

    /// Call on sleep/wake or any event after which the next delta must be flagged approximate.
    public func markDiscontinuity() { pendingDiscontinuity = true }

    /// Call when reading the counters failed. The previous good reading stays the baseline, so the next good
    /// reading measures everything since then and its rate is spread over the whole time since then.
    public func noteFailedRead() {
        if lastSampleTime != nil { pendingFailedRead = true }
    }

    /// Restores counters persisted by a previous run. Only valid within the same kernel boot:
    /// after a reboot counters restart from zero and the traffic in between cannot be measured.
    /// Returns true if the checkpoint was usable.
    @discardableResult
    public func resume(from checkpoints: [CounterCheckpoint], currentBootTime: Int64) -> Bool {
        guard let first = checkpoints.first, first.bootTime == currentBootTime, currentBootTime != 0 else { return false }
        for cp in checkpoints {
            previous[cp.name] = InterfaceSnapshot(name: cp.name, index: cp.index, rxBytes: cp.rxBytes, txBytes: cp.txBytes)
        }
        lastSampleTime = checkpoints.map(\.savedAt).max()
        pendingDiscontinuity = true
        return true
    }

    public func checkpoints(bootTime: Int64, at date: Date) -> [CounterCheckpoint] {
        previous.values.map {
            CounterCheckpoint(name: $0.name, index: $0.index, rxBytes: $0.rxBytes, txBytes: $0.txBytes, bootTime: bootTime, savedAt: date)
        }.sorted { $0.name < $1.name }
    }

    /// Ingests a full interface listing. Returns nil for the very first (baseline) reading.
    public func ingest(_ snapshots: [InterfaceSnapshot], at now: Date) -> AccountingResult? {
        defer {
            for s in snapshots { previous[s.name] = s }
            lastSampleTime = now
        }
        guard let last = lastSampleTime else { return nil }
        let elapsed = max(0, now.timeIntervalSince(last))
        var deltas: [InterfaceDelta] = []
        var rejected: [String] = []

        for snap in snapshots {
            let role = snap.role
            var rx: UInt64
            var tx: UInt64
            var event: InterfaceDelta.CounterEvent

            if let old = previous[snap.name], old.index == snap.index {
                let r = CounterDelta.between(previous: old.rxBytes, current: snap.rxBytes, width: snap.width)
                let t = CounterDelta.between(previous: old.txBytes, current: snap.txBytes, width: snap.width)
                rx = r.bytes
                tx = t.bytes
                switch (r, t) {
                case (.reset, _), (_, .reset): event = .reset
                case (.wrapped, _), (_, .wrapped): event = .wrapped
                default: event = .normal
                }
            } else {
                // Unknown name, or same name with a new kernel index: the interface was created
                // after our previous reading, so everything on its counters happened since then.
                rx = snap.rxBytes
                tx = snap.txBytes
                event = .newInterface
            }

            if !plausibility.accepts(rx, elapsed: elapsed) || !plausibility.accepts(tx, elapsed: elapsed) {
                rejected.append(snap.name)
                rx = 0
                tx = 0
            }
            if rx == 0 && tx == 0 && event == .normal { continue }
            deltas.append(InterfaceDelta(name: snap.name, role: role, rxBytes: rx, txBytes: tx, counterEvent: event))
        }

        let discontinuous = pendingDiscontinuity || elapsed > gapThreshold
        let failedRead = pendingFailedRead
        pendingDiscontinuity = false
        pendingFailedRead = false
        return AccountingResult(timestamp: now, elapsed: elapsed, interfaces: deltas,
                                isDiscontinuous: discontinuous, spansFailedRead: failedRead, rejected: rejected)
    }
}
