import SwiftUI
import NetoraCore

/// Period picker options shared by Applications, Networks and Reports.
enum PeriodOption: String, CaseIterable, Identifiable {
    case session, today, yesterday, last7, thisWeek, previousWeek, last30, thisMonth, previousMonth, thisYear, allTime, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .session: return "Current Session"
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .last7: return "Last 7 Days"
        case .thisWeek: return "This Week"
        case .previousWeek: return "Previous Week"
        case .last30: return "Last 30 Days"
        case .thisMonth: return "This Month"
        case .previousMonth: return "Previous Month"
        case .thisYear: return "This Year"
        case .allTime: return "All Time"
        case .custom: return "Custom Range…"
        }
    }

    func period(sessionStart: Date, firstRecord: Date?, custom: DateInterval) -> UsagePeriod {
        switch self {
        case .session: return .session(start: sessionStart)
        case .today: return .today
        case .yesterday: return .yesterday
        case .last7: return .last7Days
        case .thisWeek: return .thisWeek
        case .previousWeek: return .previousWeek
        case .last30: return .last30Days
        case .thisMonth: return .thisMonth
        case .previousMonth: return .previousMonth
        case .thisYear: return .thisYear
        case .allTime: return .allTime(firstRecord: firstRecord ?? Date())
        case .custom: return .custom(custom)
        }
    }
}

struct PeriodPicker: View {
    @Binding var option: PeriodOption
    @Binding var customStart: Date
    @Binding var customEnd: Date

    var body: some View {
        HStack(spacing: 8) {
            Picker("Period", selection: $option) {
                ForEach(PeriodOption.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .frame(width: 170)
            if option == .custom {
                DatePicker("From", selection: $customStart, displayedComponents: .date).labelsHidden()
                Text("–").foregroundStyle(.secondary)
                DatePicker("To", selection: $customEnd, in: customStart..., displayedComponents: .date).labelsHidden()
            }
        }
    }
}
