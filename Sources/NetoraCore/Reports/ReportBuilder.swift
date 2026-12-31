import Foundation

public struct ReportBuilder {
    public let store: UsageStore
    public let calendar: Calendar

    public init(store: UsageStore, calendar: Calendar) {
        self.store = store
        self.calendar = calendar
    }

    static func dayKey(_ d: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public static func weeklyID(start: Date, calendar: Calendar) -> String { "weekly-" + dayKey(start, calendar: calendar) }
    public static func monthlyID(start: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month], from: start)
        return String(format: "monthly-%04d-%02d", c.year!, c.month!)
    }

    /// How many apps a report lists by name; the rest are one "Other apps" row (same on screen, PDF and CSV).
    public static let weeklyAppLimit = 10
    public static let monthlyAppLimit = 15

    /// The part of `interval` a report built at `now` may read: nothing after the end of the period, and nothing
    /// after `now`. A report for a past period therefore never includes traffic recorded later.
    static func readable(_ interval: DateInterval, now: Date) -> DateInterval {
        DateInterval(start: interval.start, end: max(interval.start, min(interval.end, now)))
    }

    /// Daily figures for every day of `interval`, with usage and coverage read only up to `cutoff`.
    func days(in interval: DateInterval, cutoff: DateInterval) throws -> [DayUsage] {
        Aggregator.daily(rows: try store.bucketRows(in: cutoff), coverage: try store.coverage(in: cutoff),
                         interval: interval, calendar: calendar)
    }

    func coverage(for interval: DateInterval, days: [DayUsage], now: Date, approx: UInt64) -> Coverage {
        let effectiveEnd = min(interval.end, now)
        let periodSeconds = max(0, Int(effectiveEnd.timeIntervalSince(interval.start)))
        let monitored = days.reduce(0) { $0 + $1.monitoredSeconds }
        let unmonitored = days.filter { $0.monitoredSeconds == 0 && $0.day < effectiveEnd }
        return Coverage(monitoredSeconds: monitored, periodSeconds: periodSeconds,
                        daysWithoutData: unmonitored.filter { $0.total == 0 }.map(\.day),
                        daysWithRecoveredDataOnly: unmonitored.filter { $0.total > 0 }.map(\.day),
                        approximateBytes: approx)
    }

    /// Plan status at the end of the report (or now, for a period still running), counting usage only up to that moment.
    /// Uses each plan's current settings: NETORA keeps no history of plan edits (the report says so).
    /// A plan whose saved data can't be read is left out (the Data Plans page says so) rather than blocking every report.
    func planSnapshots(upTo cutoff: Date) throws -> [PlanSnapshot] {
        let calculator = PlanCalculator(store: store, calendar: calendar)
        return try store.loadPlans().plans.filter(\.isEnabled).map { PlanSnapshot(status: try calculator.status(for: $0, upTo: cutoff)) }
    }

    /// Report for any range (weekly reports, daily reports and custom ranges share this shape).
    /// The comparison period is the same number of calendar days immediately before.
    public func weekly(for interval: DateInterval, now: Date = Date(), id: String? = nil) throws -> WeeklyReport {
        let cut = Self.readable(interval, now: now)
        let totals = try store.totals(in: cut)
        let days = try days(in: interval, cutoff: cut)
        let observedDays = days.filter { $0.day < cut.end }
        let measured = observedDays.filter { $0.monitoredSeconds > 0 }
        let dayCount = max(1, calendar.dayStarts(in: interval).count)
        let prevStart = calendar.date(byAdding: .day, value: -dayCount, to: interval.start)!
        let previous = try store.totals(in: DateInterval(start: prevStart, end: interval.start))
        let apps = AppBreakdown(allApps: try store.appTotals(in: cut), totalBytes: totals.total, limit: Self.weeklyAppLimit)
        let avg = measured.isEmpty ? 0 : Double(measured.reduce(0) { $0 + $1.total }) / Double(measured.count)
        return WeeklyReport(
            id: id ?? Self.weeklyID(start: interval.start, calendar: calendar),
            periodStart: interval.start, periodEnd: interval.end, generatedAt: now,
            totals: totals, days: days, averageDailyBytes: avg,
            highestDay: measured.max { $0.total < $1.total },
            lowestDay: measured.min { $0.total < $1.total },
            topApps: apps.listed, otherAppsBytes: apps.otherBytes, otherAppsCount: apps.otherCount,
            unattributedAppBytes: apps.unattributedBytes,
            networks: try store.networkTotals(in: cut),
            previousTotals: previous,
            changeFraction: previous.total == 0 ? nil : (Double(totals.total) - Double(previous.total)) / Double(previous.total),
            plans: try planSnapshots(upTo: cut.end),
            // Trends need at least three monitored days; unmonitored days would fake a slope.
            trendBytesPerDay: measured.count >= 3 ? Aggregator.trendSlope(measured.map(\.total)) : 0,
            coverage: coverage(for: interval, days: days, now: now, approx: totals.approximateBytes))
    }

    public func monthly(for interval: DateInterval, now: Date = Date()) throws -> MonthlyReport {
        let cut = Self.readable(interval, now: now)
        let totals = try store.totals(in: cut)
        let days = try days(in: interval, cutoff: cut)
        let observed = days.filter { $0.day < cut.end }
        let measured = observed.filter { $0.monitoredSeconds > 0 }
        let apps = AppBreakdown(allApps: try store.appTotals(in: cut), totalBytes: totals.total, limit: Self.monthlyAppLimit)
        let avg = measured.isEmpty ? 0 : Double(measured.reduce(0) { $0 + $1.total }) / Double(measured.count)

        var previousMonths: [MonthTotal] = []
        var cursor = interval.start
        for _ in 0..<6 {
            let prev = calendar.monthInterval(containing: cursor.addingTimeInterval(-1))
            previousMonths.append(MonthTotal(monthStart: prev.start, totals: try store.totals(in: Self.readable(prev, now: now))))
            cursor = prev.start
        }

        var estimate: UInt64?
        if now < interval.end && now > interval.start && !measured.isEmpty {
            let remainingDays = interval.end.timeIntervalSince(now) / 86_400
            estimate = totals.total.plusEstimate(avg * remainingDays)
        }

        return MonthlyReport(
            id: Self.monthlyID(start: interval.start, calendar: calendar),
            periodStart: interval.start, periodEnd: interval.end, generatedAt: now,
            totals: totals, days: days, weeks: Aggregator.weekly(days: days, calendar: calendar),
            topApps: apps.listed, otherAppsBytes: apps.otherBytes, otherAppsCount: apps.otherCount,
            unattributedAppBytes: apps.unattributedBytes,
            networks: try store.networkTotals(in: cut),
            highestDay: measured.max { $0.total < $1.total }, averageDailyBytes: avg,
            plans: try planSnapshots(upTo: cut.end),
            previousMonths: previousMonths.reversed(), estimatedMonthEndBytes: estimate,
            coverage: coverage(for: interval, days: days, now: now, approx: totals.approximateBytes))
    }
}

/// Computes plan status from stored history.
public struct PlanCalculator {
    public let store: UsageStore
    public let calendar: Calendar

    public init(store: UsageStore, calendar: Calendar) {
        self.store = store
        self.calendar = calendar
    }

    /// Status of the cycle containing `now`, counting usage recorded up to `now` (never later traffic).
    public func status(for plan: DataPlan, now: Date = Date()) throws -> PlanStatus {
        let cycle = BillingCycle.interval(containing: now, resetDay: plan.resetDay, calendar: calendar)
        return try status(for: plan, cycle: cycle, cutoff: now, now: now)
    }

    /// Status as of `cutoff`, an exclusive end such as the end of a report period: the cycle is the one containing
    /// the last moment before `cutoff`, and only usage before `cutoff` counts.
    public func status(for plan: DataPlan, upTo cutoff: Date) throws -> PlanStatus {
        let lastMoment = cutoff.addingTimeInterval(-1)
        let cycle = BillingCycle.interval(containing: lastMoment, resetDay: plan.resetDay, calendar: calendar)
        return try status(for: plan, cycle: cycle, cutoff: cutoff, now: lastMoment)
    }

    private func status(for plan: DataPlan, cycle: DateInterval, cutoff: Date, now: Date) throws -> PlanStatus {
        let used = ReportBuilder.readable(cycle, now: cutoff)
        let today = ReportBuilder.readable(calendar.dayInterval(containing: now), now: cutoff)
        let rows: [Aggregator.Row]
        let todayBytes: UInt64
        switch plan.networkFilter {
        case .some(let ids) where ids.isEmpty:
            // A plan restricted to no networks counts nothing (the store would read an empty list as "all networks").
            rows = []
            todayBytes = 0
        case let ids:
            rows = try store.bucketRows(in: used, networkIDs: ids)
            todayBytes = try store.totals(in: today, networkIDs: ids).total
        }
        let split = Aggregator.split(rows: rows, offPeak: plan.offPeak, calendar: calendar)
        return PlanStatus(plan: plan, cycle: cycle, usedBytes: split.peak, offPeakUsedBytes: split.offPeak, todayBytes: todayBytes,
                          now: now, calendar: calendar)
    }
}
