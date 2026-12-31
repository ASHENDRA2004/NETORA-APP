import Foundation

/// How much of a period NETORA actually observed. Shown on every report so gaps are never hidden.
public struct Coverage: Codable, Equatable, Sendable {
    public var monitoredSeconds: Int
    public var periodSeconds: Int
    /// Days (local) with no monitoring and no recorded traffic at all.
    /// (Reports saved by NETORA 1.0.2 and earlier also listed days with recovered traffic here; see `split(days:)`.)
    public var daysWithoutData: [Date]
    /// Days with traffic but no continuous monitoring: the bytes were recovered from system counters after a gap
    /// (sleep, restart), so they are real but their timing is approximate. Nil in reports saved before this existed.
    public var daysWithRecoveredDataOnly: [Date]?
    /// Bytes whose timing/network is approximate (recovered after restarts or sleep).
    public var approximateBytes: UInt64

    public init(monitoredSeconds: Int, periodSeconds: Int, daysWithoutData: [Date], daysWithRecoveredDataOnly: [Date]?, approximateBytes: UInt64) {
        self.monitoredSeconds = monitoredSeconds
        self.periodSeconds = periodSeconds
        self.daysWithoutData = daysWithoutData
        self.daysWithRecoveredDataOnly = daysWithRecoveredDataOnly
        self.approximateBytes = approximateBytes
    }

    public var fraction: Double { periodSeconds == 0 ? 0 : min(1, Double(monitoredSeconds) / Double(periodSeconds)) }
    public var isComplete: Bool { fraction >= 0.98 && daysWithoutData.isEmpty && (daysWithRecoveredDataOnly ?? []).isEmpty }

    /// Unmonitored days split into truly empty days and days with recovered traffic. Uses the stored split when
    /// present; for older saved reports it is rebuilt from the report's daily figures.
    public func split(days: [DayUsage]) -> (empty: [Date], recoveredOnly: [Date]) {
        if let recovered = daysWithRecoveredDataOnly { return (daysWithoutData, recovered) }
        let withBytes = Set(days.filter { $0.total > 0 }.map(\.day))
        return (daysWithoutData.filter { !withBytes.contains($0) }, daysWithoutData.filter { withBytes.contains($0) })
    }

    /// The plain-language coverage note shown on screen and in the PDF.
    /// `bytes` formats a byte count; `day` formats a date.
    public func sentences(days: [DayUsage], bytes: (UInt64) -> String, day: (Date) -> String) -> [String] {
        func list(_ dates: [Date]) -> String {
            dates.prefix(6).map(day).joined(separator: ", ") + (dates.count > 6 ? "…" : "")
        }
        let (empty, recovered) = split(days: days)
        let total = days.reduce(UInt64(0)) { $0 + $1.total }
        var parts: [String] = []
        if monitoredSeconds == 0 && total > 0 {
            parts.append("There was no continuous monitoring in this period. The \(bytes(total)) shown was recovered from system counters after gaps (sleep or restarts), so its timing and network are approximate.")
        } else {
            parts.append("Monitoring coverage: \(String(format: "%.1f", fraction * 100))% of the period.")
        }
        if !recovered.isEmpty && !(monitoredSeconds == 0 && total > 0) {
            parts.append("No continuous monitoring on \(recovered.count) day(s), but traffic was recovered for them from system counters: \(list(recovered)).")
        }
        if !empty.isEmpty {
            parts.append("No data for \(empty.count) day(s): \(list(empty)).")
        }
        if approximateBytes > 0 && !(monitoredSeconds == 0 && total > 0) {
            parts.append("\(bytes(approximateBytes)) was recovered from system counters after a gap (restart or sleep); its exact timing and network are unknown.")
        }
        parts.append("Traffic while the Mac was off, or before NETORA's first launch, cannot be measured and is not included. Figures cover this Mac only and may differ from your ISP's count.")
        return parts
    }
}

/// Per-app rows for a report: the listed apps, one "Other apps" row for the rest, and traffic no app was seen for.
/// Screen, PDF and CSV all use this, so they show the same rows. When per-app counts are not larger than the
/// network total, `listed + otherBytes + unattributedBytes == totalBytes` exactly.
public struct AppBreakdown: Equatable, Sendable {
    public var listed: [AppUsage]
    /// Traffic of apps beyond the list.
    public var otherBytes: UInt64
    /// How many apps `otherBytes` covers; nil when unknown (reports saved before this was recorded).
    public var otherCount: Int?
    public var unattributedBytes: UInt64
    public var totalBytes: UInt64

    /// From the full, sorted list of apps.
    public init(allApps: [AppUsage], totalBytes: UInt64, limit: Int) {
        listed = Array(allApps.prefix(limit))
        let rest = allApps.dropFirst(limit)
        otherBytes = rest.reduce(UInt64(0)) { $0 + $1.total }
        otherCount = rest.count
        let appSum = allApps.reduce(UInt64(0)) { $0 + $1.total }
        unattributedBytes = totalBytes.minusClamped(appSum)
        self.totalBytes = totalBytes
    }

    /// From a report's stored fields. Older saved reports did not store the "other" figure; it is derived as
    /// what is left after the listed apps and the unattributed traffic.
    public init(topApps: [AppUsage], otherBytes: UInt64?, otherCount: Int?, unattributedBytes: UInt64, totalBytes: UInt64, limit: Int) {
        listed = Array(topApps.prefix(limit))
        let beyondLimit = topApps.dropFirst(limit)
        let listedSum = listed.reduce(UInt64(0)) { $0 + $1.total }
        if let otherBytes {
            self.otherBytes = otherBytes + beyondLimit.reduce(UInt64(0)) { $0 + $1.total }
            self.otherCount = otherCount.map { $0 + beyondLimit.count }
        } else {
            self.otherBytes = totalBytes.minusClamped(listedSum).minusClamped(unattributedBytes)
            self.otherCount = nil
        }
        self.unattributedBytes = unattributedBytes
        self.totalBytes = totalBytes
    }

    public var attributedBytes: UInt64 { listed.reduce(UInt64(0)) { $0 + $1.total } + otherBytes }
    /// Per-app measurements can slightly exceed the network total (they come from a different system counter).
    /// When they do, the rows can't add up exactly; this is by how much.
    public var excessOverTotal: UInt64 { attributedBytes.minusClamped(totalBytes) }

    public var otherLabel: String {
        guard let n = otherCount else { return "Other apps" }
        return n == 1 ? "Other apps (1 app)" : "Other apps (\(n) apps)"
    }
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
    /// Traffic of the apps beyond `topApps`, and how many they are. Nil in reports saved by NETORA 1.0.2 and earlier.
    public var otherAppsBytes: UInt64?
    public var otherAppsCount: Int?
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
    /// Traffic of the apps beyond `topApps`, and how many they are. Nil in reports saved by NETORA 1.0.2 and earlier.
    public var otherAppsBytes: UInt64?
    public var otherAppsCount: Int?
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

public extension WeeklyReport {
    var appBreakdown: AppBreakdown {
        AppBreakdown(topApps: topApps, otherBytes: otherAppsBytes, otherCount: otherAppsCount,
                     unattributedBytes: unattributedAppBytes, totalBytes: totals.total, limit: ReportBuilder.weeklyAppLimit)
    }
}

public extension MonthlyReport {
    var appBreakdown: AppBreakdown {
        AppBreakdown(topApps: topApps, otherBytes: otherAppsBytes, otherCount: otherAppsCount,
                     unattributedBytes: unattributedAppBytes, totalBytes: totals.total, limit: ReportBuilder.monthlyAppLimit)
    }
}

/// What kind of period a report covers. Decides its title and what it is compared with, in the app and in exports.
public enum ReportPeriod: Equatable, Sendable {
    case weekly
    case monthly
    case daily
    /// A custom range of `days` calendar days.
    case custom(days: Int)

    public var title: String {
        switch self {
        case .weekly: return "Weekly Report"
        case .monthly: return "Monthly Report"
        case .daily: return "Daily Report"
        case .custom: return "Usage Report"
        }
    }

    /// What the change is measured against, e.g. "previous week".
    public var comparisonLabel: String {
        switch self {
        case .weekly: return "previous week"
        case .monthly: return "previous month"
        case .daily: return "previous day"
        case .custom(let days): return days == 1 ? "previous day" : "previous \(days) days"
        }
    }

    /// Row name for the comparison total in CSV exports.
    public var csvPreviousTotalKey: String {
        switch self {
        case .weekly: return "previous_week_total"
        case .monthly: return "previous_month_total"
        case .daily: return "previous_day_total"
        case .custom: return "previous_period_total"
        }
    }
}

/// Why a saved report can't be shown as saved. Messages are for the user.
public enum SavedReportError: Error, Equatable, Sendable, LocalizedError {
    /// The record is gone (for example removed with "Delete everything").
    case missing
    /// The saved data could not be read, e.g. it was written in a format this version doesn't understand.
    case unreadable(detail: String)

    public var errorDescription: String? {
        switch self {
        case .missing:
            return "This saved report is no longer stored on this Mac."
        case .unreadable:
            return "This saved report couldn’t be opened. It may have been saved by a different version of NETORA, or the saved copy is damaged."
        }
    }

    /// For logs only.
    public var technicalDetail: String {
        switch self {
        case .missing: return "no stored record"
        case .unreadable(let d): return d
        }
    }
}

public enum SavedReport {
    public static func weekly(_ stored: StoredReport?) throws -> WeeklyReport {
        try decode(WeeklyReport.self, stored)
    }

    public static func monthly(_ stored: StoredReport?) throws -> MonthlyReport {
        try decode(MonthlyReport.self, stored)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ stored: StoredReport?) throws -> T {
        guard let stored else { throw SavedReportError.missing }
        do {
            return try ReportExporter.decoder().decode(T.self, from: stored.json)
        } catch {
            throw SavedReportError.unreadable(detail: "\(error)")
        }
    }

    /// Shown with a report that was rebuilt from today's database instead of the saved copy.
    public static func rebuiltNotice(rebuiltAt: Date, formatDate: (Date) -> String) -> String {
        "Rebuilt on \(formatDate(rebuiltAt)) from the usage history NETORA has now, not the saved copy. It can differ from the original report: detail older than your history setting may have been removed, and data plans use their current settings."
    }

    /// Explains which plan settings a report's allowance figures use. NETORA doesn't keep a history of plan edits,
    /// so a report built after its period ended uses the plan settings at the time it was built.
    public static func planSettingsNote(periodEnd: Date, generatedAt: Date, formatDate: (Date) -> String) -> String {
        if generatedAt >= periodEnd {
            return "Usage is counted up to the end of this period. Allowances and billing cycles use the plan settings as they were on \(formatDate(generatedAt)), when this report was built; changes made to a plan before then are applied to the whole period."
        }
        return "Usage is counted up to \(formatDate(generatedAt)). Allowances use the current plan settings."
    }
}
