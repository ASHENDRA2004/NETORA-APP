import Foundation

/// When weekly/monthly reports are generated. Default: Monday 08:00 for the previous Monday–Sunday.
public struct ReportSchedule: Codable, Equatable, Sendable {
    /// Calendar weekday, 1 = Sunday … 7 = Saturday.
    public var weekday: Int
    public var hour: Int
    public var minute: Int
    public var weeklyEnabled: Bool
    public var monthlyEnabled: Bool

    public init(weekday: Int = 2, hour: Int = 8, minute: Int = 0, weeklyEnabled: Bool = true, monthlyEnabled: Bool = true) {
        self.weekday = weekday
        self.hour = hour
        self.minute = minute
        self.weeklyEnabled = weeklyEnabled
        self.monthlyEnabled = monthlyEnabled
    }

    public static let `default` = ReportSchedule()
}

public enum ReportScheduler {
    /// The first moment matching the schedule's weekday/time at or after `date`.
    public static func nextOccurrence(onOrAfter date: Date, schedule: ReportSchedule, calendar: Calendar) -> Date {
        var comps = DateComponents()
        comps.weekday = schedule.weekday
        comps.hour = schedule.hour
        comps.minute = schedule.minute
        comps.second = 0
        if let exact = calendar.date(bySettingHour: schedule.hour, minute: schedule.minute, second: 0, of: date),
           calendar.component(.weekday, from: date) == schedule.weekday, exact >= date {
            return exact
        }
        return calendar.nextDate(after: date, matching: comps, matchingPolicy: .nextTime) ?? date
    }

    /// Completed weeks whose report is due (scheduled time passed) and not yet generated.
    /// Catches up on reports missed while the Mac was asleep or NETORA was closed (max `limit`).
    public static func dueWeeks(now: Date, schedule: ReportSchedule, calendar: Calendar, trackingSince: Date,
                                isGenerated: (String) throws -> Bool, limit: Int = 8) rethrows -> [DateInterval] {
        guard schedule.weeklyEnabled else { return [] }
        var result: [DateInterval] = []
        var week = calendar.weekInterval(containing: now)
        for _ in 0..<52 {
            week = calendar.weekInterval(containing: week.start.addingTimeInterval(-1))
            if week.end <= trackingSince { break }
            let due = nextOccurrence(onOrAfter: week.end, schedule: schedule, calendar: calendar)
            guard due <= now else { continue }
            if try !isGenerated(ReportBuilder.weeklyID(start: week.start, calendar: calendar)) { result.append(week) }
            if result.count >= limit { break }
        }
        return result.reversed()
    }

    /// Completed months whose report is due (first day of the next month at the scheduled time).
    public static func dueMonths(now: Date, schedule: ReportSchedule, calendar: Calendar, trackingSince: Date,
                                 isGenerated: (String) throws -> Bool, limit: Int = 3) rethrows -> [DateInterval] {
        guard schedule.monthlyEnabled else { return [] }
        var result: [DateInterval] = []
        var month = calendar.monthInterval(containing: now)
        for _ in 0..<24 {
            month = calendar.monthInterval(containing: month.start.addingTimeInterval(-1))
            if month.end <= trackingSince { break }
            let due = calendar.date(bySettingHour: schedule.hour, minute: schedule.minute, second: 0, of: month.end) ?? month.end
            guard due <= now else { continue }
            if try !isGenerated(ReportBuilder.monthlyID(start: month.start, calendar: calendar)) { result.append(month) }
            if result.count >= limit { break }
        }
        return result.reversed()
    }
}
