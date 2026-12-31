import Foundation

/// Live values produced by each interface sample.
public struct LiveSample: Equatable, Sendable {
    public var timestamp: Date
    public var downloadRate: Double
    public var uploadRate: Double
    public var vpnDownloadRate: Double
    public var vpnUploadRate: Double
    public var rxBytes: UInt64
    public var txBytes: UInt64
    public var isDiscontinuous: Bool
    public var perInterface: [String: (rx: Double, tx: Double)]

    public static func == (a: LiveSample, b: LiveSample) -> Bool {
        a.timestamp == b.timestamp && a.rxBytes == b.rxBytes && a.txBytes == b.txBytes
    }
}

/// Turns accounting results into storage batches, attributing interface traffic to the network that
/// interface was connected to *at that moment*. Traffic that spans a gap (sleep, restart) is stored as
/// `unattributed` + approximate, because we have no evidence of which network carried it.
public final class UsageEngine {
    public let accountant: InterfaceAccountant
    public private(set) var batch = UsageBatch()
    public private(set) var session = Totals()
    private var excludeNextFromSession = false

    public init(accountant: InterfaceAccountant = InterfaceAccountant()) {
        self.accountant = accountant
    }

    /// Restore persisted checkpoints. Traffic since the checkpoint is real OS-measured traffic,
    /// recorded as approximate (time & network unknown) and excluded from the current session.
    @discardableResult
    public func resume(from checkpoints: [CounterCheckpoint], bootTime: Int64) -> Bool {
        let ok = accountant.resume(from: checkpoints, currentBootTime: bootTime)
        excludeNextFromSession = ok
        return ok
    }

    /// - Parameter networkFor: maps a BSD interface name to the network it is currently on.
    @discardableResult
    public func ingest(_ snapshots: [InterfaceSnapshot], at now: Date, networkFor: (String) -> NetworkProfile?) -> LiveSample? {
        guard let result = accountant.ingest(snapshots, at: now) else { return nil }
        apply(result, networkFor: networkFor)
        let elapsed = result.elapsed
        let live = !result.isDiscontinuous && elapsed > 0
        var per: [String: (rx: Double, tx: Double)] = [:]
        if live {
            for d in result.interfaces { per[d.name] = (Double(d.rxBytes) / elapsed, Double(d.txBytes) / elapsed) }
        }
        return LiveSample(timestamp: now,
                          downloadRate: live ? Double(result.countedRx) / elapsed : 0,
                          uploadRate: live ? Double(result.countedTx) / elapsed : 0,
                          vpnDownloadRate: live ? Double(result.tunnelRx) / elapsed : 0,
                          vpnUploadRate: live ? Double(result.tunnelTx) / elapsed : 0,
                          rxBytes: result.countedRx, txBytes: result.countedTx,
                          isDiscontinuous: result.isDiscontinuous, perInterface: per)
    }

    func apply(_ result: AccountingResult, networkFor: (String) -> NetworkProfile?) {
        // A continuous interval is shared between the buckets it overlaps in proportion to time. Traffic that
        // spans a gap has no reliable timing: it stays in the bucket where it was measured, flagged approximate.
        let segments = result.isDiscontinuous
            ? [BucketSplit.Segment(bucket: TimeBucket.start(for: result.timestamp), seconds: result.elapsed)]
            : BucketSplit.segments(from: result.timestamp.addingTimeInterval(-result.elapsed), to: result.timestamp)
        let weights = segments.map(\.seconds)
        var seen: [String: NetworkProfile] = [:]
        for d in result.interfaces where d.role.isCounted {
            let bytes = d.rxBytes + d.txBytes
            guard bytes > 0 else { continue }
            var networkID = NetworkProfile.unattributedID
            if !result.isDiscontinuous, var profile = networkFor(d.name) {
                profile.lastSeen = result.timestamp
                networkID = profile.id
                seen[profile.id] = profile
            }
            let rx = BucketSplit.shares(of: d.rxBytes, weights: weights)
            let tx = BucketSplit.shares(of: d.txBytes, weights: weights)
            for (i, segment) in segments.enumerated() where rx[i] + tx[i] > 0 {
                batch.add(UsageBucket(bucket: segment.bucket, networkID: networkID, rxBytes: rx[i], txBytes: tx[i],
                                      approximateBytes: result.isDiscontinuous ? rx[i] + tx[i] : 0))
            }
        }
        for p in seen.values {
            if let i = batch.networks.firstIndex(where: { $0.id == p.id }) { batch.networks[i].lastSeen = p.lastSeen }
            else { batch.networks.append(p) }
        }
        // Only time NETORA actually watched counts as monitored: not gaps, and not intervals with a failed reading.
        if !result.isDiscontinuous && !result.spansFailedRead {
            addCoverage(end: result.timestamp, seconds: result.elapsed)
        }
        if excludeNextFromSession {
            excludeNextFromSession = false
        } else {
            session = session + Totals(rxBytes: result.countedRx, txBytes: result.countedTx,
                                       approximateBytes: result.isDiscontinuous ? result.countedRx + result.countedTx : 0)
        }
    }

    /// Credits monitored time to the bucket(s) the interval [end − seconds, end] overlaps.
    func addCoverage(end: Date, seconds: TimeInterval) {
        for segment in BucketSplit.segments(from: end.addingTimeInterval(-seconds), to: end) {
            let whole = Int(segment.seconds.rounded())
            if whole > 0 { batch.addCoverage(bucket: segment.bucket, seconds: whole) }
        }
    }

    /// Adds per-app deltas measured over `[start, end]`. A short interval is split across buckets like interface
    /// traffic; without a start (first reading) or across a gap the bytes go to the bucket of `end`.
    public func addApps(_ deltas: [(app: AppIdentity, rx: UInt64, tx: UInt64)], from start: Date?, to end: Date) {
        let segments: [BucketSplit.Segment]
        if let start, end.timeIntervalSince(start) <= accountant.gapThreshold {
            segments = BucketSplit.segments(from: start, to: end)
        } else {
            segments = [BucketSplit.Segment(bucket: TimeBucket.start(for: end), seconds: 0)]
        }
        let weights = segments.map(\.seconds)
        for d in deltas where d.rx + d.tx > 0 {
            let rx = BucketSplit.shares(of: d.rx, weights: weights)
            let tx = BucketSplit.shares(of: d.tx, weights: weights)
            for (i, segment) in segments.enumerated() where rx[i] + tx[i] > 0 {
                batch.add(AppBucket(bucket: segment.bucket, app: d.app, rxBytes: rx[i], txBytes: tx[i]))
            }
        }
    }

    public func addApps(_ deltas: [(app: AppIdentity, rx: UInt64, tx: UInt64)], at now: Date) {
        addApps(deltas, from: nil, to: now)
    }

    /// Drops readings not yet written (after "delete everything" succeeded). Counter baselines are kept, so
    /// only traffic from now on is counted.
    public func discardPending() {
        batch = UsageBatch()
    }

    /// Moves readings not yet saved from a network whose name was just forgotten to its new anonymous ID,
    /// so the next save can't write the old ID or name back.
    public func forgetNetwork(id: String, as newID: String) {
        batch.forgetNetwork(id: id, as: newID)
    }

    /// Starts a new session total (after "delete everything").
    public func resetSession() {
        session = Totals()
        excludeNextFromSession = false
    }

    /// Hands over the pending batch with current counter checkpoints, and starts a new one.
    public func takeBatch(bootTime: Int64, at date: Date) -> UsageBatch {
        var out = batch
        out.checkpoints = accountant.checkpoints(bootTime: bootTime, at: date)
        batch = UsageBatch()
        return out
    }

    /// Puts a batch back if writing it failed, so nothing is lost.
    public func restore(_ failed: UsageBatch) {
        for u in failed.usage { batch.add(u) }
        for a in failed.apps { batch.add(a) }
        for (b, s) in failed.coverage { batch.addCoverage(bucket: b, seconds: s) }
        for n in failed.networks where !batch.networks.contains(where: { $0.id == n.id }) { batch.networks.append(n) }
    }
}
