import SwiftUI
import NetoraCore

enum MenuBarMode: String, CaseIterable, Identifiable, Codable {
    case iconOnly, speeds, todayUsage, remaining, speedAndTotal
    var id: String { rawValue }
    var title: String {
        switch self {
        case .iconOnly: return "Icon only"
        case .speeds: return "Download & upload speed"
        case .todayUsage: return "Today's usage"
        case .remaining: return "Remaining allowance"
        case .speedAndTotal: return "Speed & today's total"
        }
    }
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var colorScheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
}

/// User preferences (UserDefaults). Usage data itself lives in SQLite, never here.
@MainActor
final class SettingsStore: ObservableObject {
    private let d = UserDefaults.standard

    @Published var menuBarMode: MenuBarMode { didSet { d.set(menuBarMode.rawValue, forKey: "menuBarMode") } }
    @Published var showWiFiIconInMenuBar: Bool { didSet { d.set(showWiFiIconInMenuBar, forKey: "showWiFiIcon") } }
    @Published var unitStyle: UnitStyle { didSet { d.set(unitStyle.rawValue, forKey: "unitStyle") } }
    @Published var sampleInterval: Double { didSet { d.set(sampleInterval, forKey: "sampleInterval") } }
    @Published var perAppMonitoring: Bool { didSet { d.set(perAppMonitoring, forKey: "perAppMonitoring") } }
    @Published var appearance: AppearanceMode { didSet { d.set(appearance.rawValue, forKey: "appearance") } }
    @Published var retentionDays: Int { didSet { d.set(retentionDays, forKey: "retentionDays") } }
    @Published var notificationsEnabled: Bool { didSet { d.set(notificationsEnabled, forKey: "notificationsEnabled") } }
    @Published var primaryPlanID: String { didSet { d.set(primaryPlanID, forKey: "primaryPlanID") } }
    @Published var showDockIconWithDashboard: Bool { didSet { d.set(showDockIconWithDashboard, forKey: "showDockIcon") } }
    @Published var reportSchedule: ReportSchedule { didSet { save(reportSchedule, "reportSchedule") } }
    @Published var alertPrefs: AlertPreferences { didSet { save(alertPrefs, "alertPrefs") } }
    @Published var hasCompletedOnboarding: Bool { didSet { d.set(hasCompletedOnboarding, forKey: "onboarded") } }

    init() {
        menuBarMode = MenuBarMode(rawValue: d.string(forKey: "menuBarMode") ?? "") ?? .speedAndTotal
        showWiFiIconInMenuBar = d.object(forKey: "showWiFiIcon") as? Bool ?? true
        unitStyle = UnitStyle(rawValue: d.string(forKey: "unitStyle") ?? "") ?? .decimal
        let interval = d.double(forKey: "sampleInterval")
        sampleInterval = interval > 0 ? interval : 2
        perAppMonitoring = d.object(forKey: "perAppMonitoring") as? Bool ?? true
        appearance = AppearanceMode(rawValue: d.string(forKey: "appearance") ?? "") ?? .system
        retentionDays = d.object(forKey: "retentionDays") as? Int ?? 0
        notificationsEnabled = d.object(forKey: "notificationsEnabled") as? Bool ?? true
        primaryPlanID = d.string(forKey: "primaryPlanID") ?? ""
        showDockIconWithDashboard = d.object(forKey: "showDockIcon") as? Bool ?? true
        reportSchedule = Self.load("reportSchedule") ?? .default
        alertPrefs = Self.load("alertPrefs") ?? AlertPreferences()
        hasCompletedOnboarding = d.bool(forKey: "onboarded")
    }

    private func save<T: Encodable>(_ v: T, _ key: String) {
        do {
            d.set(try JSONEncoder().encode(v), forKey: key)
        } catch {
            // The previous saved value stays in place; the new one applies until NETORA quits.
            NSLog("NETORA: saving the setting %@ failed: %@", key, "\(error)")
        }
    }

    /// nil if the setting was never saved, or if what was saved can't be read (then the default is used and logged).
    private static func load<T: Decodable>(_ key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            NSLog("NETORA: the saved setting %@ couldn't be read, so the default is used: %@", key, "\(error)")
            return nil
        }
    }

    var calendar: Calendar { .netora(timeZone: .current, firstWeekday: 2) }

    func bytes(_ v: UInt64) -> String { ByteFormatter.string(v, style: unitStyle) }
    func bytes(_ v: Double) -> String { ByteFormatter.string(v, style: unitStyle) }
    func rate(_ v: Double) -> String { ByteFormatter.rate(v, style: unitStyle) }
}
