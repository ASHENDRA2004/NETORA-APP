import Foundation

/// A user-defined data package, e.g. "Home Internet — 100 GB, resets on the 1st".
public struct DataPlan: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var limitBytes: UInt64
    /// Day of month the cycle resets (1…31). Values past the month's length clamp to its last day.
    public var resetDay: Int
    /// Warning / critical thresholds as fractions (0.8 = 80 %).
    public var warningThreshold: Double
    public var criticalThreshold: Double
    /// Networks this plan applies to. Empty = all traffic on all networks (incl. unattributed).
    public var networkIDs: [String]
    /// Optional daily cap that triggers its own alert.
    public var dailyLimitBytes: UInt64?
    /// Optional off-peak window with its own allowance (traffic inside it does not consume `limitBytes`).
    public var offPeak: OffPeakWindow?
    public var isEnabled: Bool

    public init(id: UUID = UUID(), name: String, limitBytes: UInt64, resetDay: Int = 1,
                warningThreshold: Double = 0.8, criticalThreshold: Double = 0.95,
                networkIDs: [String] = [], dailyLimitBytes: UInt64? = nil,
                offPeak: OffPeakWindow? = nil, isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.limitBytes = limitBytes
        self.resetDay = resetDay
        self.warningThreshold = warningThreshold
        self.criticalThreshold = criticalThreshold
        self.networkIDs = networkIDs
        self.dailyLimitBytes = dailyLimitBytes
        self.offPeak = offPeak
        self.isEnabled = isEnabled
    }
}

/// Off-peak window, in local wall-clock hours. `startHour > endHour` wraps past midnight (e.g. 0 → 8 or 23 → 7).
public struct OffPeakWindow: Codable, Hashable, Sendable {
    public var startHour: Int
    public var endHour: Int
    public var limitBytes: UInt64

    public init(startHour: Int, endHour: Int, limitBytes: UInt64) {
        self.startHour = startHour
        self.endHour = endHour
        self.limitBytes = limitBytes
    }

    public func contains(hour: Int) -> Bool {
        if startHour == endHour { return false }
        if startHour < endHour { return hour >= startHour && hour < endHour }
        return hour >= startHour || hour < endHour
    }
}

public enum BillingCycle {
    /// The billing cycle containing `date`, for a plan resetting on `resetDay`.
    public static func interval(containing date: Date, resetDay: Int, calendar: Calendar) -> DateInterval {
        let day = max(1, min(31, resetDay))
        func resetDate(year: Int, month: Int) -> Date {
            var comps = DateComponents(year: year, month: month, day: 1)
            let firstOfMonth = calendar.date(from: comps)!
            let daysInMonth = calendar.range(of: .day, in: .month, for: firstOfMonth)!.count
            comps.day = min(day, daysInMonth)
            return calendar.startOfDay(for: calendar.date(from: comps)!)
        }
        let comps = calendar.dateComponents([.year, .month], from: date)
        var start = resetDate(year: comps.year!, month: comps.month!)
        if start > date {
            let prev = calendar.date(byAdding: .month, value: -1, to: calendar.date(from: DateComponents(year: comps.year, month: comps.month, day: 1))!)!
            let p = calendar.dateComponents([.year, .month], from: prev)
            start = resetDate(year: p.year!, month: p.month!)
        }
        let startComps = calendar.dateComponents([.year, .month], from: start)
        let nextMonth = calendar.date(byAdding: .month, value: 1, to: calendar.date(from: DateComponents(year: startComps.year, month: startComps.month, day: 1))!)!
        let n = calendar.dateComponents([.year, .month], from: nextMonth)
        let end = resetDate(year: n.year!, month: n.month!)
        return DateInterval(start: start, end: end)
    }
}

/// Computed status of a plan for its current cycle. All forecasts are estimates from recorded usage.
public struct PlanStatus: Equatable, Sendable {
    public var plan: DataPlan
    public var cycle: DateInterval
    public var usedBytes: UInt64
    public var offPeakUsedBytes: UInt64
    public var todayBytes: UInt64
    public var now: Date

    public init(plan: DataPlan, cycle: DateInterval, usedBytes: UInt64, offPeakUsedBytes: UInt64 = 0, todayBytes: UInt64 = 0, now: Date) {
        self.plan = plan
        self.cycle = cycle
        self.usedBytes = usedBytes
        self.offPeakUsedBytes = offPeakUsedBytes
        self.todayBytes = todayBytes
        self.now = now
    }

    public var remainingBytes: UInt64 { plan.limitBytes.minusClamped(usedBytes) }
    public var fractionUsed: Double { plan.limitBytes == 0 ? 0 : Double(usedBytes) / Double(plan.limitBytes) }

    public var elapsedDays: Double { max(now.timeIntervalSince(cycle.start), 0) / 86_400 }
    public var remainingDays: Double { max(cycle.end.timeIntervalSince(now), 0) / 86_400 }
    public var remainingWholeDays: Int { Int(ceil(remainingDays)) }

    /// Average per day so far this cycle (uses at least one day to avoid absurd early projections).
    public var averageDailyBytes: Double { Double(usedBytes) / max(elapsedDays, 1) }

    /// Even split of what remains across the days left.
    public var recommendedDailyBytes: Double { Double(remainingBytes) / max(remainingDays, 1) }

    /// Estimate: usage at cycle end if the current average continues.
    public var projectedCycleBytes: UInt64 { usedBytes + UInt64(averageDailyBytes * remainingDays) }

    /// Estimate: when the allowance runs out at the current pace; nil if it would not before reset.
    public var estimatedExhaustion: Date? {
        if usedBytes >= plan.limitBytes { return now }
        guard averageDailyBytes > 0 else { return nil }
        let days = Double(remainingBytes) / averageDailyBytes
        let date = now.addingTimeInterval(days * 86_400)
        return date < cycle.end ? date : nil
    }

    public var level: Level {
        if fractionUsed >= 1 { return .exhausted }
        if fractionUsed >= plan.criticalThreshold { return .critical }
        if fractionUsed >= plan.warningThreshold { return .warning }
        return .normal
    }

    public enum Level: String, Sendable { case normal, warning, critical, exhausted }
}
