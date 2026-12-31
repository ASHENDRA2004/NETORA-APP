import Foundation

/// A notification NETORA wants to post. `key` is unique per occurrence and is persisted once sent,
/// which guarantees no repeated alerts (e.g. 90 % fires once per billing cycle, not every sample).
public struct AlertCandidate: Equatable, Sendable {
    public var key: String
    public var title: String
    public var body: String
    public var category: Category

    public enum Category: String, Sendable { case allowance, daily, unusual, background, report, cycleReset }

    public init(key: String, title: String, body: String, category: Category) {
        self.key = key
        self.title = title
        self.body = body
        self.category = category
    }
}

public struct AlertPreferences: Codable, Equatable, Sendable {
    public var thresholds: [Int] = [50, 75, 90, 100]
    public var allowanceAlerts = true
    public var dailyLimitAlerts = true
    public var unusualUsageAlerts = true
    public var backgroundDownloadAlerts = true
    public var reportAlerts = true
    public var cycleResetAlerts = true
    /// Rate considered "rapid" for background download alerts.
    public var backgroundRateBytesPerSecond: Double = 2_000_000
    /// How long the rate must be sustained.
    public var backgroundSustainSeconds: Double = 60

    public init() {}
}

public enum AlertEngine {
    /// A plan threshold stored as a fraction (0.57) as the whole percentage the user picked (57).
    /// Rounds to the nearest whole number: 0.57 × 100 is 56.99999… in floating point and must not become 56.
    public static func wholePercent(_ fraction: Double) -> Int {
        guard fraction.isFinite else { return 0 }
        return Int((min(max(fraction, 0), 10) * 100).rounded())
    }

    /// The thresholds to check for a plan: the global ones plus the plan's warning and critical levels.
    public static func thresholds(global: [Int], plan: DataPlan) -> [Int] {
        Array(Set(global + [wholePercent(plan.warningThreshold), wholePercent(plan.criticalThreshold)])).sorted()
    }

    static func dayKey(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", c.year!, c.month!, c.day!)
    }

    /// Returns at most one allowance alert: the highest threshold crossed that has not been sent.
    /// Lower thresholds that were skipped over (e.g. a large download jumping 40 % → 95 %) are not sent afterwards.
    public static func allowance(status: PlanStatus, thresholds: [Int], wasSent: (String) throws -> Bool) rethrows -> AlertCandidate? {
        let pct = status.fractionUsed * 100
        let crossed = thresholds.sorted().filter { Double($0) <= pct }
        guard let highest = crossed.last else { return nil }
        let cycleID = Int(status.cycle.start.timeIntervalSince1970)
        let higherOrEqualSent = try thresholds.filter { $0 >= highest }.contains { try wasSent("plan.\(status.plan.id).\(cycleID).\($0)") }
        if higherOrEqualSent { return nil }
        let key = "plan.\(status.plan.id).\(cycleID).\(highest)"
        let title = highest >= 100 ? "\(status.plan.name): allowance used up" : "\(status.plan.name): \(highest)% of allowance used"
        let body = "Used \(ByteFormatter.string(status.usedBytes)) of \(ByteFormatter.string(status.plan.limitBytes)). "
            + "\(ByteFormatter.string(status.remainingBytes)) left for \(status.remainingWholeDays) day(s). Locally measured; your ISP's count may differ."
        return AlertCandidate(key: key, title: title, body: body, category: .allowance)
    }

    public static func dailyLimit(plan: DataPlan, todayBytes: UInt64, now: Date, calendar: Calendar) -> AlertCandidate? {
        guard let limit = plan.dailyLimitBytes, limit > 0, todayBytes >= limit else { return nil }
        return AlertCandidate(key: "daily.\(plan.id).\(dayKey(now, calendar))",
                              title: "Daily limit reached",
                              body: "\(plan.name): \(ByteFormatter.string(todayBytes)) used today (limit \(ByteFormatter.string(limit))).",
                              category: .daily)
    }

    /// "Unusual" = today already exceeds twice the recent daily average *and* at least 1 GB.
    public static func unusualUsage(todayBytes: UInt64, recentDailyAverage: Double, now: Date, calendar: Calendar) -> AlertCandidate? {
        guard recentDailyAverage > 0, Double(todayBytes) > max(recentDailyAverage * 2, 1_000_000_000) else { return nil }
        return AlertCandidate(key: "unusual.\(dayKey(now, calendar))",
                              title: "Unusually high data usage today",
                              body: "\(ByteFormatter.string(todayBytes)) so far — more than twice your recent daily average of \(ByteFormatter.string(recentDailyAverage)).",
                              category: .unusual)
    }

    /// Fires once per app per hour when a non-frontmost app downloads fast for a sustained period.
    public static func backgroundDownload(appID: String, appName: String, sustainedSeconds: Double, rate: Double,
                                          prefs: AlertPreferences, now: Date) -> AlertCandidate? {
        guard rate >= prefs.backgroundRateBytesPerSecond, sustainedSeconds >= prefs.backgroundSustainSeconds else { return nil }
        let hour = Int(now.timeIntervalSince1970 / 3600)
        return AlertCandidate(key: "bg.\(appID).\(hour)",
                              title: "\(appName) is downloading in the background",
                              body: "About \(ByteFormatter.rate(rate)) for over \(Int(sustainedSeconds)) seconds.",
                              category: .background)
    }

    public static func cycleReset(plan: DataPlan, cycle: DateInterval) -> AlertCandidate {
        AlertCandidate(key: "reset.\(plan.id).\(Int(cycle.start.timeIntervalSince1970))",
                       title: "\(plan.name): new billing cycle",
                       body: "Your \(ByteFormatter.string(plan.limitBytes)) allowance has reset.",
                       category: .cycleReset)
    }
}

/// Tracks how long each app has been downloading above a threshold (for background-download alerts).
public struct SustainedRateTracker {
    private var since: [String: Date] = [:]
    public init() {}

    /// Apps currently above the threshold.
    public var trackedIDs: Set<String> { Set(since.keys) }

    /// Forgets every timer (after a gap or when monitoring restarts: "sustained" needs continuous evidence).
    public mutating func reset() { since.removeAll() }

    /// Returns seconds the app has continuously exceeded `threshold`.
    public mutating func update(appID: String, rate: Double, threshold: Double, now: Date) -> Double {
        if rate >= threshold {
            let start = since[appID] ?? now
            since[appID] = start
            return now.timeIntervalSince(start)
        }
        since[appID] = nil
        return 0
    }
}

/// What happened to an alert NETORA wanted to show.
public enum AlertOutcome: Equatable, Sendable {
    /// Not shown on purpose (notifications are off in NETORA, or macOS doesn't allow them). Recorded as handled,
    /// so it is not replayed later when notifications are turned back on.
    case suppressed(reason: String)
    /// macOS accepted the notification. Recorded as sent.
    case queued
    /// macOS refused it for another reason. Not recorded, so it is tried again at the next check while it still
    /// applies (alert keys are per cycle, day or hour, so an out-of-date alert is never tried again).
    case failed(detail: String)

    /// Whether the alert's key should be stored so it is never shown again.
    public var recordsKey: Bool {
        switch self {
        case .suppressed, .queued: return true
        case .failed: return false
        }
    }

    /// For the log. Never includes the alert's text, which can contain plan, network or app names.
    public var logLabel: String {
        switch self {
        case .suppressed(let reason): return "suppressed (\(reason))"
        case .queued: return "queued"
        case .failed(let detail): return "failed (\(detail))"
        }
    }
}
