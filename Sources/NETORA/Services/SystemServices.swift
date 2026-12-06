import Foundation
import UserNotifications
import ServiceManagement
import NetoraCore

/// Local notifications only. Nothing leaves the Mac.
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()
    /// UNUserNotificationCenter crashes in a process without a bundle (e.g. `swift run`).
    private var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }
    var onOpenReport: ((String) -> Void)?

    func setUp() {
        guard available else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorization() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func authorizationStatus(_ done: @escaping (UNAuthorizationStatus) -> Void) {
        guard available else { done(.denied); return }
        UNUserNotificationCenter.current().getNotificationSettings { s in
            DispatchQueue.main.async { done(s.authorizationStatus) }
        }
    }

    func post(_ alert: AlertCandidate, userInfo: [String: String] = [:]) {
        guard available else {
            NSLog("NETORA alert (no bundle, not posted): \(alert.title) — \(alert.body)")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = alert.category == .allowance ? .default : nil
        content.threadIdentifier = alert.category.rawValue
        content.userInfo = userInfo
        let req = UNNotificationRequest(identifier: alert.key, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let id = response.notification.request.content.userInfo["reportID"] as? String {
            DispatchQueue.main.async { self.onOpenReport?(id) }
        }
        completionHandler()
    }
}

/// Launch at login via the supported `SMAppService` API (macOS 13+). No helper app or launch agent plist.
enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static var requiresApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func set(_ enabled: Bool) throws {
        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
