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
