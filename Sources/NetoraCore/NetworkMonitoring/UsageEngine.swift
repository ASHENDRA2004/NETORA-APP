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
        let bucket = TimeBucket.start(for: result.timestamp)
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
            batch.add(UsageBucket(bucket: bucket, networkID: networkID, rxBytes: d.rxBytes, txBytes: d.txBytes,
                                  approximateBytes: result.isDiscontinuous ? bytes : 0))
        }
        for p in seen.values {
            if let i = batch.networks.firstIndex(where: { $0.id == p.id }) { batch.networks[i].lastSeen = p.lastSeen }
            else { batch.networks.append(p) }
        }
        if !result.isDiscontinuous {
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
        var remaining = seconds
        var cursorEnd = end.timeIntervalSince1970
        while remaining > 0.0001 {
            let bucket = TimeBucket.start(for: Date(timeIntervalSince1970: cursorEnd - 0.0001))
            let inBucket = min(remaining, cursorEnd - Double(bucket))
            batch.addCoverage(bucket: bucket, seconds: Int(inBucket.rounded()))
            remaining -= inBucket
            cursorEnd = Double(bucket)
        }
    }

    public func addApps(_ deltas: [(app: AppIdentity, rx: UInt64, tx: UInt64)], at now: Date) {
        let bucket = TimeBucket.start(for: now)
        for d in deltas where d.rx + d.tx > 0 {
            batch.add(AppBucket(bucket: bucket, app: d.app, rxBytes: d.rx, txBytes: d.tx))
        }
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
