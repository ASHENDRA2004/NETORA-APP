import Foundation

/// Storage granularity. Every real-world UTC offset is a multiple of 15 minutes
/// (e.g. +05:30, +05:45), so 15-minute buckets aggregate exactly into local days,
/// across time-zone changes and daylight-saving transitions.
public enum TimeBucket {
    public static let seconds: Int64 = 900

    public static func start(for date: Date) -> Int64 {
        let t = Int64(floor(date.timeIntervalSince1970))
        return t - ((t % seconds) + seconds) % seconds
    }

    public static func date(_ bucket: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(bucket)) }
}

public extension Calendar {
    /// ISO-like calendar: weeks start Monday, in the user's current time zone.
    static func netora(timeZone: TimeZone = .current, firstWeekday: Int = 2) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        cal.firstWeekday = firstWeekday
        cal.minimumDaysInFirstWeek = 4
        cal.locale = Locale.current
        return cal
    }

    func weekInterval(containing date: Date) -> DateInterval {
        dateInterval(of: .weekOfYear, for: date) ?? DateInterval(start: startOfDay(for: date), duration: 7 * 86_400)
    }

    func monthInterval(containing date: Date) -> DateInterval {
        dateInterval(of: .month, for: date) ?? DateInterval(start: startOfDay(for: date), duration: 30 * 86_400)
    }

    func dayInterval(containing date: Date) -> DateInterval {
        dateInterval(of: .day, for: date) ?? DateInterval(start: startOfDay(for: date), duration: 86_400)
    }

    /// Every local day start inside the interval (DST-safe: uses calendar arithmetic, not 86 400 s).
    func dayStarts(in interval: DateInterval) -> [Date] {
        var result: [Date] = []
        var day = startOfDay(for: interval.start)
        while day < interval.end {
            result.append(day)
            guard let next = self.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }
}

/// The history periods offered throughout the UI.
public enum UsagePeriod: Hashable, Sendable, Identifiable {
    case session(start: Date)
    case today, yesterday, last7Days, thisWeek, previousWeek
    case last30Days, thisMonth, previousMonth, thisYear
    case custom(DateInterval)
    case allTime(firstRecord: Date)

    public var id: String { title }

    public var title: String {
        switch self {
        case .session: return "Current Session"
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .last7Days: return "Last 7 Days"
        case .thisWeek: return "This Week"
        case .previousWeek: return "Previous Week"
        case .last30Days: return "Last 30 Days"
        case .thisMonth: return "This Month"
        case .previousMonth: return "Previous Month"
        case .thisYear: return "This Year"
        case .custom: return "Custom Range"
        case .allTime: return "All Time"
        }
    }

    public func interval(now: Date = Date(), calendar: Calendar = .netora()) -> DateInterval {
        let today = calendar.dayInterval(containing: now)
        func clampEnd(_ i: DateInterval) -> DateInterval { i }
        switch self {
        case .session(let start):
            return DateInterval(start: min(start, now), end: now)
        case .today:
            return today
        case .yesterday:
            let start = calendar.date(byAdding: .day, value: -1, to: today.start)!
            return DateInterval(start: start, end: today.start)
        case .last7Days:
            return DateInterval(start: calendar.date(byAdding: .day, value: -6, to: today.start)!, end: today.end)
        case .thisWeek:
            return calendar.weekInterval(containing: now)
        case .previousWeek:
            let week = calendar.weekInterval(containing: now)
            return calendar.weekInterval(containing: week.start.addingTimeInterval(-1))
        case .last30Days:
            return DateInterval(start: calendar.date(byAdding: .day, value: -29, to: today.start)!, end: today.end)
        case .thisMonth:
            return calendar.monthInterval(containing: now)
        case .previousMonth:
            let month = calendar.monthInterval(containing: now)
            return calendar.monthInterval(containing: month.start.addingTimeInterval(-1))
        case .thisYear:
            return calendar.dateInterval(of: .year, for: now) ?? today
        case .custom(let interval):
            return interval
        case .allTime(let first):
            return DateInterval(start: min(first, now), end: max(now, today.end))
        }
    }
}
