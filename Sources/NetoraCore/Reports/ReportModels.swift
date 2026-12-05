import Foundation

/// How much of a period NETORA actually observed. Shown on every report so gaps are never hidden.
public struct Coverage: Codable, Equatable, Sendable {
    public var monitoredSeconds: Int
    public var periodSeconds: Int
    /// Days (local) with no monitoring at all.
    public var daysWithoutData: [Date]
    /// Bytes whose timing/network is approximate (recovered after restarts or sleep).
    public var approximateBytes: UInt64

    public var fraction: Double { periodSeconds == 0 ? 0 : min(1, Double(monitoredSeconds) / Double(periodSeconds)) }
    public var isComplete: Bool { fraction >= 0.98 && daysWithoutData.isEmpty }
}

public struct PlanSnapshot: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var limitBytes: UInt64
    public var usedBytes: UInt64
    public var remainingBytes: UInt64
    public var cycleStart: Date
    public var cycleEnd: Date
    /// Estimate based on recorded usage so far.
    public var projectedCycleBytes: UInt64

    public init(status: PlanStatus) {
        id = status.plan.id
        name = status.plan.name
        limitBytes = status.plan.limitBytes
        usedBytes = status.usedBytes
        remainingBytes = status.remainingBytes
        cycleStart = status.cycle.start
        cycleEnd = status.cycle.end
        projectedCycleBytes = status.projectedCycleBytes
    }
}

public struct WeeklyReport: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var periodStart: Date
    public var periodEnd: Date
    public var generatedAt: Date
    public var totals: Totals
    public var days: [DayUsage]
    public var averageDailyBytes: Double
    public var highestDay: DayUsage?
    public var lowestDay: DayUsage?
    public var topApps: [AppUsage]
    /// Interface traffic not attributed to any process (process exited between samples, kernel traffic, etc.).
    public var unattributedAppBytes: UInt64
    public var networks: [NetworkUsage]
    public var previousTotals: Totals
    /// (this − previous) / previous; nil when there is no previous data.
    public var changeFraction: Double?
    public var plans: [PlanSnapshot]
    public var trendBytesPerDay: Double
    public var coverage: Coverage
}

public struct MonthTotal: Codable, Equatable, Sendable, Identifiable {
    public var monthStart: Date
    public var totals: Totals
    public var id: Date { monthStart }

    public init(monthStart: Date, totals: Totals) {
        self.monthStart = monthStart
        self.totals = totals
    }
}

public struct MonthlyReport: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var periodStart: Date
    public var periodEnd: Date
    public var generatedAt: Date
    public var totals: Totals
    public var days: [DayUsage]
    public var weeks: [DayUsage]
    public var topApps: [AppUsage]
    public var unattributedAppBytes: UInt64
    public var networks: [NetworkUsage]
    public var highestDay: DayUsage?
    public var averageDailyBytes: Double
    public var plans: [PlanSnapshot]
    public var previousMonths: [MonthTotal]
    /// Estimated total at month end — only for a month still in progress. Always an estimate.
    public var estimatedMonthEndBytes: UInt64?
    public var coverage: Coverage
}

public enum ReportKind: String, Codable, Sendable { case weekly, monthly, custom }
