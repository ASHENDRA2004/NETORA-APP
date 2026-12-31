import Foundation

/// One row of the live per-app table: the current rate (zero once it is out of date) and the total since launch.
public struct LiveAppRate: Identifiable, Equatable, Sendable {
    public var app: AppIdentity
    public var downloadRate: Double
    public var uploadRate: Double
    public var sessionRx: UInt64
    public var sessionTx: UInt64
    public var id: String { app.id }

    public init(app: AppIdentity, downloadRate: Double, uploadRate: Double, sessionRx: UInt64, sessionTx: UInt64) {
        self.app = app
        self.downloadRate = downloadRate
        self.uploadRate = uploadRate
        self.sessionRx = sessionRx
        self.sessionTx = sessionTx
    }
}

/// What one successful per-app sample produced.
public struct AppSampleOutcome {
    /// Bytes per app since the previous successful sample, to be stored.
    public var deltas: [(app: AppIdentity, rx: UInt64, tx: UInt64)]
    /// When the measured interval began (nil for the first sample after a reset) and ended.
    public var intervalStart: Date?
    public var intervalEnd: Date
    /// True if the interval is longer than the gap threshold: the bytes are real, but no live rate is shown.
    public var spansGap: Bool
    public var live: [LiveAppRate]
    public var alerts: [AlertCandidate]
}

/// Per-app monitoring state, kept on the monitor queue.
///
/// * **On/off and resets (M1):** switching per-app monitoring off or on, waking from sleep or deleting all data
///   starts a new *epoch*: process baselines, sample timing and sustained-download timers are reset, and a sample
///   that was already running when the epoch changed is thrown away. Traffic from the time monitoring was off is
///   never attributed.
/// * **Attempts vs successes (M7):** the schedule follows attempts, rates follow successes. A failed sample
///   does not move the baseline, so the next good one measures the whole time since the last good one. Rates
///   expire when no sample has succeeded recently, and a gap resets the sustained-download timers.
/// * **Bounded memory (M10):** session totals (since launch) are kept apart from live rates. When there are more
///   than `maxSessionEntries` apps, the ones inactive the longest are folded into one "Other apps" row, so totals
///   stay exact and memory stays bounded over long sessions.
public final class AppActivityTracker {
    public static let earlierAppsID = "session.earlier-apps"
    public static let earlierApps = AppIdentity(id: earlierAppsID, displayName: "Other apps earlier this session",
                                                bundlePath: nil, isSystem: false)

    private struct Entry {
        var app: AppIdentity
        var rx: UInt64
        var tx: UInt64
        var lastActive: Date
    }

    public private(set) var isEnabled: Bool
    /// Changes whenever baselines are reset. A sample must carry the epoch it started in.
    public private(set) var epoch: UInt64 = 0
    public private(set) var lastAttempt: Date?
    public private(set) var lastSuccess: Date?
    public private(set) var consecutiveFailures = 0

    /// Longer than this between two good samples is a gap.
    public var gapThreshold: TimeInterval = 30
    /// A rate older than this is shown as zero.
    public var rateLifetime: TimeInterval = 10
    public var maxLiveRows = 60
    public var maxSessionEntries = 400

    private let accountant = ProcessAccountant()
    private var session: [String: Entry] = [:]
    private var rates: [String: (rx: Double, tx: Double)] = [:]
    private var ratesAt: Date?
    private var sustained = SustainedRateTracker()

    public init(enabled: Bool) {
        isEnabled = enabled
    }

    /// Adjusts the gap and rate lifetime to the sampling interval.
    public func configure(sampleInterval: TimeInterval) {
        gapThreshold = max(30, sampleInterval * 5)
        rateLifetime = max(10, sampleInterval * 3)
    }

    /// Turns per-app monitoring on or off. Any change resets baselines, timing and alert timers.
    public func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        resetBaselines()
    }

    /// Forgets process baselines and timing (sleep, toggle, deletion) and starts a new epoch.
    public func resetBaselines() {
        epoch &+= 1
        accountant.reset()
        lastAttempt = nil
        lastSuccess = nil
        consecutiveFailures = 0
        rates.removeAll()
        ratesAt = nil
        sustained.reset()
    }

    /// Starts a new session (after "delete everything").
    public func resetSession() {
        session.removeAll()
        resetBaselines()
    }

    public func isDue(at now: Date, interval: TimeInterval) -> Bool {
        guard isEnabled else { return false }
        guard let lastAttempt else { return true }
        return now.timeIntervalSince(lastAttempt) >= max(interval, 2) - 0.05
    }

    /// Records that a sample is starting and returns the epoch it belongs to.
    public func beginAttempt(at now: Date) -> UInt64 {
        lastAttempt = now
        return epoch
    }

    /// A sample failed. Returns false if it belonged to an earlier epoch (then nothing changes).
    @discardableResult
    public func recordFailure(epoch sampleEpoch: UInt64) -> Bool {
        guard isEnabled, sampleEpoch == epoch else { return false }
        consecutiveFailures += 1
        return true
    }

    /// Clears rates that are older than `rateLifetime`. Returns true if it just did, so the caller can publish.
    public func expireStaleRates(at now: Date) -> Bool {
        guard let ratesAt, now.timeIntervalSince(ratesAt) > rateLifetime else { return false }
        rates.removeAll()
        self.ratesAt = nil
        return true
    }

    /// Ingests a successful sample. Returns nil if the sample started in an earlier epoch or monitoring is off.
    public func ingest(_ rows: [ProcessCounter], epoch sampleEpoch: UInt64, at now: Date,
                       startTimeOf: (Int32) -> UInt64?, identify: (Int32, String) -> AppIdentity,
                       frontmostBundlePath: String?, alertPrefs: AlertPreferences) -> AppSampleOutcome? {
        guard isEnabled, sampleEpoch == epoch else { return nil }
        let previous = lastSuccess
        let elapsed = previous.map { now.timeIntervalSince($0) } ?? 0
        let spansGap = previous != nil && elapsed > gapThreshold

        var grouped: [String: (app: AppIdentity, rx: UInt64, tx: UInt64)] = [:]
        for d in accountant.ingest(rows, at: now, startTimeOf: startTimeOf) {
            let app = identify(d.pid, d.name)
            var g = grouped[app.id] ?? (app, 0, 0)
            g.rx += d.rxBytes
            g.tx += d.txBytes
            grouped[app.id] = g
        }
        lastSuccess = now
        consecutiveFailures = 0

        for (id, g) in grouped {
            var e = session[id] ?? Entry(app: g.app, rx: 0, tx: 0, lastActive: now)
            e.app = g.app
            e.rx += g.rx
            e.tx += g.tx
            e.lastActive = now
            session[id] = e
        }
        foldInactiveEntries(keeping: Set(grouped.keys))

        // A rate needs a recent good sample to compare with; after a gap it would only be a long average.
        rates.removeAll()
        if previous != nil, !spansGap, elapsed > 0 {
            for (id, g) in grouped { rates[id] = (Double(g.rx) / elapsed, Double(g.tx) / elapsed) }
        }
        ratesAt = now

        var alerts: [AlertCandidate] = []
        if spansGap || !alertPrefs.backgroundDownloadAlerts {
            sustained.reset()
        }
        if alertPrefs.backgroundDownloadAlerts {
            for id in Set(rates.keys).union(sustained.trackedIDs) {
                let rate = rates[id]?.rx ?? 0
                let app = session[id]?.app
                let isFront = app?.bundlePath != nil && app?.bundlePath == frontmostBundlePath
                let seconds = sustained.update(appID: id, rate: isFront ? 0 : rate,
                                               threshold: alertPrefs.backgroundRateBytesPerSecond, now: now)
                if let app, let alert = AlertEngine.backgroundDownload(appID: id, appName: app.displayName, sustainedSeconds: seconds,
                                                                       rate: rate, prefs: alertPrefs, now: now) {
                    alerts.append(alert)
                }
            }
        }

        return AppSampleOutcome(deltas: Array(grouped.values), intervalStart: previous, intervalEnd: now,
                                spansGap: spansGap, live: liveRows(), alerts: alerts)
    }

    /// The live table: apps with the highest current rate first, then the highest session total.
    public func liveRows() -> [LiveAppRate] {
        var rows = session.map { id, e in
            LiveAppRate(app: e.app, downloadRate: rates[id]?.rx ?? 0, uploadRate: rates[id]?.tx ?? 0, sessionRx: e.rx, sessionTx: e.tx)
        }
        rows.sort { ($0.downloadRate + $0.uploadRate, $0.sessionRx + $0.sessionTx, $0.id) > ($1.downloadRate + $1.uploadRate, $1.sessionRx + $1.sessionTx, $1.id) }
        return Array(rows.prefix(maxLiveRows))
    }

    /// Bytes per app since launch (or since "delete everything"), largest first.
    public func sessionUsage() -> [AppUsage] {
        session.values.map { AppUsage(app: $0.app, rxBytes: $0.rx, txBytes: $0.tx) }
            .sorted { ($0.total, $0.id) > ($1.total, $1.id) }
    }

    public var sessionEntryCount: Int { session.count }

    private func foldInactiveEntries(keeping active: Set<String>) {
        guard session.count > maxSessionEntries else { return }
        // Fold down to 80 % so this runs rarely, not on every sample.
        let target = maxSessionEntries * 4 / 5
        let candidates = session.values
            .filter { $0.app.id != Self.earlierAppsID && !active.contains($0.app.id) }
            .sorted { $0.lastActive < $1.lastActive }
        var other = session[Self.earlierAppsID] ?? Entry(app: Self.earlierApps, rx: 0, tx: 0, lastActive: .distantPast)
        for e in candidates {
            if session.count <= target { break }
            other.rx += e.rx
            other.tx += e.tx
            other.lastActive = max(other.lastActive, e.lastActive)
            session[e.app.id] = nil
            session[Self.earlierAppsID] = other
        }
    }
}
