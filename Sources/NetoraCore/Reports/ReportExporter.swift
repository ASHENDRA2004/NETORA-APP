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

    public static func csv(_ r: WeeklyReport, calendar: Calendar) -> String {
        var out: [String] = []
        out.append("NETORA Weekly Report,\(day(r.periodStart, calendar)),\(day(r.periodEnd.addingTimeInterval(-1), calendar))")
        out.append("")
        out.append("metric,value_bytes")
        out.append("total,\(r.totals.total)")
        out.append("downloaded,\(r.totals.rxBytes)")
        out.append("uploaded,\(r.totals.txBytes)")
        out.append("average_daily,\(Int(r.averageDailyBytes))")
        out.append("previous_week_total,\(r.previousTotals.total)")
        out.append("change_percent,\(r.changeFraction.map { String(format: "%.1f", $0 * 100) } ?? "n/a")")
        out.append("approximate_bytes,\(r.coverage.approximateBytes)")
        out.append("monitoring_coverage_percent,\(String(format: "%.1f", r.coverage.fraction * 100))")
        out.append("")
        out.append(dailyCSV(r.days, calendar: calendar))
        out.append("")
        out.append(appsCSV(r.topApps, unattributed: r.unattributedAppBytes))
        out.append("")
        out.append(networksCSV(r.networks))
        return out.joined(separator: "\n") + "\n"
    }

    public static func csv(_ r: MonthlyReport, calendar: Calendar) -> String {
        var out: [String] = []
        out.append("NETORA Monthly Report,\(day(r.periodStart, calendar)),\(day(r.periodEnd.addingTimeInterval(-1), calendar))")
        out.append("")
        out.append("metric,value_bytes")
        out.append("total,\(r.totals.total)")
        out.append("downloaded,\(r.totals.rxBytes)")
        out.append("uploaded,\(r.totals.txBytes)")
        out.append("average_daily,\(Int(r.averageDailyBytes))")
        if let e = r.estimatedMonthEndBytes { out.append("estimated_month_end (estimate),\(e)") }
        out.append("monitoring_coverage_percent,\(String(format: "%.1f", r.coverage.fraction * 100))")
        out.append("")
        out.append(dailyCSV(r.days, calendar: calendar))
        out.append("")
        out.append(appsCSV(r.topApps, unattributed: r.unattributedAppBytes))
        out.append("")
        out.append(networksCSV(r.networks))
        return out.joined(separator: "\n") + "\n"
    }

    public static func dailyCSV(_ days: [DayUsage], calendar: Calendar) -> String {
        var lines = ["date,downloaded_bytes,uploaded_bytes,total_bytes,monitored_seconds"]
        for d in days { lines.append("\(day(d.day, calendar)),\(d.rxBytes),\(d.txBytes),\(d.total),\(d.monitoredSeconds)") }
        return lines.joined(separator: "\n")
    }

    static func appsCSV(_ apps: [AppUsage], unattributed: UInt64) -> String {
        var lines = ["application,downloaded_bytes,uploaded_bytes,total_bytes"]
        for a in apps { lines.append("\(CSV.escape(a.app.displayName)),\(a.rxBytes),\(a.txBytes),\(a.total)") }
        lines.append("Unattributed traffic,,,\(unattributed)")
        return lines.joined(separator: "\n")
    }

    static func networksCSV(_ nets: [NetworkUsage]) -> String {
        var lines = ["network,kind,downloaded_bytes,uploaded_bytes,total_bytes"]
        for n in nets { lines.append("\(CSV.escape(n.name)),\(n.kind.rawValue),\(n.rxBytes),\(n.txBytes),\(n.total)") }
        return lines.joined(separator: "\n")
    }
}
