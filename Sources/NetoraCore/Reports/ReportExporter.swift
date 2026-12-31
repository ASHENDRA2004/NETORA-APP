import Foundation

/// CSV and JSON exports. (PDF is rendered by the app layer with SwiftUI + Swift Charts.)
public enum ReportExporter {
    public static func json<T: Encodable>(_ value: T) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(value)
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    static func day(_ d: Date, _ cal: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// CSV for a weekly, daily or custom-range report. `period` sets the title and the comparison row,
    /// so a daily export never calls itself weekly.
    public static func csv(_ r: WeeklyReport, period: ReportPeriod, calendar: Calendar) -> String {
        var out: [String] = []
        out.append("NETORA \(period.title),\(day(r.periodStart, calendar)),\(day(r.periodEnd.addingTimeInterval(-1), calendar))")
        out.append("")
        out.append("metric,value_bytes")
        out.append("total,\(r.totals.total)")
        out.append("downloaded,\(r.totals.rxBytes)")
        out.append("uploaded,\(r.totals.txBytes)")
        out.append("average_daily,\(wholeBytes(r.averageDailyBytes))")
        out.append("compared_with,\(CSV.escape(period.comparisonLabel))")
        out.append("\(period.csvPreviousTotalKey),\(r.previousTotals.total)")
        out.append("change_percent,\(r.changeFraction.map { String(format: "%.1f", $0 * 100) } ?? "n/a")")
        out.append("approximate_bytes,\(r.coverage.approximateBytes)")
        out.append("monitoring_coverage_percent,\(String(format: "%.1f", r.coverage.fraction * 100))")
        out.append("")
        out.append(dailyCSV(r.days, calendar: calendar))
        out.append("")
        out.append(appsCSV(r.appBreakdown))
        out.append("")
        out.append(networksCSV(r.networks))
        return out.joined(separator: "\n") + "\n"
    }

    public static func csv(_ r: MonthlyReport, calendar: Calendar) -> String {
        let period = ReportPeriod.monthly
        var out: [String] = []
        out.append("NETORA \(period.title),\(day(r.periodStart, calendar)),\(day(r.periodEnd.addingTimeInterval(-1), calendar))")
        out.append("")
        out.append("metric,value_bytes")
        out.append("total,\(r.totals.total)")
        out.append("downloaded,\(r.totals.rxBytes)")
        out.append("uploaded,\(r.totals.txBytes)")
        out.append("average_daily,\(wholeBytes(r.averageDailyBytes))")
        if let previous = r.previousMonths.last {
            out.append("compared_with,\(CSV.escape(period.comparisonLabel))")
            out.append("\(period.csvPreviousTotalKey),\(previous.totals.total)")
        }
        if let e = r.estimatedMonthEndBytes { out.append("estimated_month_end (estimate),\(e)") }
        out.append("approximate_bytes,\(r.coverage.approximateBytes)")
        out.append("monitoring_coverage_percent,\(String(format: "%.1f", r.coverage.fraction * 100))")
        out.append("")
        out.append(dailyCSV(r.days, calendar: calendar))
        out.append("")
        out.append(appsCSV(r.appBreakdown))
        out.append("")
        out.append(networksCSV(r.networks))
        return out.joined(separator: "\n") + "\n"
    }

    /// An average in whole bytes for CSV (never traps on an out-of-range value).
    static func wholeBytes(_ value: Double) -> UInt64 { UInt64(0).plusEstimate(value) }

    public static func dailyCSV(_ days: [DayUsage], calendar: Calendar) -> String {
        var lines = ["date,downloaded_bytes,uploaded_bytes,total_bytes,monitored_seconds"]
        for d in days { lines.append("\(day(d.day, calendar)),\(d.rxBytes),\(d.txBytes),\(d.total),\(d.monitoredSeconds)") }
        return lines.joined(separator: "\n")
    }

    /// The same rows as the report on screen: listed apps, "Other apps" (when there are more), unattributed traffic.
    static func appsCSV(_ apps: AppBreakdown) -> String {
        var lines = ["application,downloaded_bytes,uploaded_bytes,total_bytes"]
        for a in apps.listed { lines.append("\(CSV.escape(a.app.displayName)),\(a.rxBytes),\(a.txBytes),\(a.total)") }
        if apps.otherBytes > 0 || (apps.otherCount ?? 0) > 0 { lines.append("\(CSV.escape(apps.otherLabel)),,,\(apps.otherBytes)") }
        lines.append("Unattributed traffic,,,\(apps.unattributedBytes)")
        return lines.joined(separator: "\n")
    }

    static func networksCSV(_ nets: [NetworkUsage]) -> String {
        var lines = ["network,kind,downloaded_bytes,uploaded_bytes,total_bytes"]
        for n in nets { lines.append("\(CSV.escape(n.name)),\(n.kind.rawValue),\(n.rxBytes),\(n.txBytes),\(n.total)") }
        return lines.joined(separator: "\n")
    }
}
