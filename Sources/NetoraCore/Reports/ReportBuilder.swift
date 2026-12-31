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

    func coverage(for interval: DateInterval, days: [DayUsage], now: Date, approx: UInt64) -> Coverage {
        let effectiveEnd = min(interval.end, now)
        let periodSeconds = max(0, Int(effectiveEnd.timeIntervalSince(interval.start)))
        let monitored = days.reduce(0) { $0 + $1.monitoredSeconds }
        let missing = days.filter { $0.monitoredSeconds == 0 && $0.day < effectiveEnd }.map(\.day)
        return Coverage(monitoredSeconds: monitored, periodSeconds: periodSeconds, daysWithoutData: missing, approximateBytes: approx)
    }

    func planSnapshots(at date: Date) throws -> [PlanSnapshot] {
        try store.plans().filter(\.isEnabled).map { PlanSnapshot(status: try PlanCalculator(store: store, calendar: calendar).status(for: $0, now: date)) }
    }

    /// Report for any range (weekly reports, daily reports and custom ranges share this shape).
    /// The comparison period is the same number of calendar days immediately before.
    public func weekly(for interval: DateInterval, now: Date = Date(), id: String? = nil) throws -> WeeklyReport {
        let totals = try store.totals(in: interval)
        let days = try store.daily(in: interval, calendar: calendar)
        let observedDays = days.filter { $0.day < min(interval.end, now) }
        let measured = observedDays.filter { $0.monitoredSeconds > 0 }
        let dayCount = max(1, calendar.dayStarts(in: interval).count)
        let prevStart = calendar.date(byAdding: .day, value: -dayCount, to: interval.start)!
        let previous = try store.totals(in: DateInterval(start: prevStart, end: interval.start))
        let apps = try store.appTotals(in: interval)
        let appSum = apps.reduce(UInt64(0)) { $0 + $1.total }
        let avg = measured.isEmpty ? 0 : Double(measured.reduce(0) { $0 + $1.total }) / Double(measured.count)
        return WeeklyReport(
            id: id ?? Self.weeklyID(start: interval.start, calendar: calendar),
            periodStart: interval.start, periodEnd: interval.end, generatedAt: now,
            totals: totals, days: days, averageDailyBytes: avg,
            highestDay: measured.max { $0.total < $1.total },
            lowestDay: measured.min { $0.total < $1.total },
            topApps: Array(apps.prefix(10)),
            unattributedAppBytes: totals.total.minusClamped(appSum),
            networks: try store.networkTotals(in: interval),
            previousTotals: previous,
            changeFraction: previous.total == 0 ? nil : (Double(totals.total) - Double(previous.total)) / Double(previous.total),
            plans: try planSnapshots(at: min(interval.end.addingTimeInterval(-1), now)),
            // Trends need at least three monitored days; unmonitored days would fake a slope.
            trendBytesPerDay: measured.count >= 3 ? Aggregator.trendSlope(measured.map(\.total)) : 0,
            coverage: coverage(for: interval, days: days, now: now, approx: totals.approximateBytes))
    }

    public func monthly(for interval: DateInterval, now: Date = Date()) throws -> MonthlyReport {
        let totals = try store.totals(in: interval)
        let days = try store.daily(in: interval, calendar: calendar)
        let observed = days.filter { $0.day < min(interval.end, now) }
        let measured = observed.filter { $0.monitoredSeconds > 0 }
        let apps = try store.appTotals(in: interval)
        let appSum = apps.reduce(UInt64(0)) { $0 + $1.total }
        let avg = measured.isEmpty ? 0 : Double(measured.reduce(0) { $0 + $1.total }) / Double(measured.count)

        var previousMonths: [MonthTotal] = []
        var cursor = interval.start
        for _ in 0..<6 {
            let prev = calendar.monthInterval(containing: cursor.addingTimeInterval(-1))
            previousMonths.append(MonthTotal(monthStart: prev.start, totals: try store.totals(in: prev)))
            cursor = prev.start
        }

        var estimate: UInt64?
        if now < interval.end && now > interval.start && !measured.isEmpty {
            let remainingDays = interval.end.timeIntervalSince(now) / 86_400
            estimate = totals.total + UInt64(avg * remainingDays)
        }

        return MonthlyReport(
            id: Self.monthlyID(start: interval.start, calendar: calendar),
            periodStart: interval.start, periodEnd: interval.end, generatedAt: now,
            totals: totals, days: days, weeks: Aggregator.weekly(days: days, calendar: calendar),
            topApps: Array(apps.prefix(15)), unattributedAppBytes: totals.total.minusClamped(appSum),
            networks: try store.networkTotals(in: interval),
            highestDay: measured.max { $0.total < $1.total }, averageDailyBytes: avg,
            plans: try planSnapshots(at: min(interval.end.addingTimeInterval(-1), now)),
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

    public func status(for plan: DataPlan, now: Date = Date()) throws -> PlanStatus {
        let cycle = BillingCycle.interval(containing: now, resetDay: plan.resetDay, calendar: calendar)
        let ids = plan.networkIDs.isEmpty ? nil : plan.networkIDs
        let rows = try store.bucketRows(in: cycle, networkIDs: ids)
        let split = Aggregator.split(rows: rows, offPeak: plan.offPeak, calendar: calendar)
        let today = try store.totals(in: calendar.dayInterval(containing: now), networkIDs: ids).total
        return PlanStatus(plan: plan, cycle: cycle, usedBytes: split.peak, offPeakUsedBytes: split.offPeak, todayBytes: today, now: now)
    }
}
