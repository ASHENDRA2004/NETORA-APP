import Foundation
import UserNotifications
import ServiceManagement
import NetoraCore

/// Local notifications only. Nothing leaves the Mac. Lives on the main actor; the delegate callbacks, which macOS
/// may call on any thread, only pass plain values back to it.
@MainActor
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
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error { NSLog("NETORA: asking for notification permission failed: %@", error.localizedDescription) }
            else if !granted { NSLog("NETORA: notifications were not allowed.") }
        }
    }

    func authorizationStatus(_ done: @escaping @MainActor @Sendable (UNAuthorizationStatus) -> Void) {
        guard available else { done(.denied); return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async { done(status) }
        }
    }

    /// Hands the alert to macOS. `done` runs on the main actor with `.queued` only once macOS accepted it.
    func post(_ alert: AlertCandidate, userInfo: [String: String] = [:],
              done: @escaping @MainActor @Sendable (AlertOutcome) -> Void) {
        guard available else {
            // Not running as an app bundle (developer builds): macOS can't show notifications.
            done(.suppressed(reason: "not running as an app bundle"))
            return
        }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = alert.category == .allowance ? .default : nil
        content.threadIdentifier = alert.category.rawValue
        content.userInfo = userInfo
        let req = UNNotificationRequest(identifier: alert.key, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { error in
            let outcome: AlertOutcome
            if let error {
                // The user turned NETORA's notifications off in System Settings: that is a choice, not a failure.
                if (error as? UNError)?.code == .notificationsNotAllowed {
                    outcome = .suppressed(reason: "not allowed in System Settings")
                } else {
                    outcome = .failed(detail: error.localizedDescription)
                }
            } else {
                outcome = .queued
            }
            DispatchQueue.main.async { done(outcome) }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let reportID = response.notification.request.content.userInfo["reportID"] as? String
        if let reportID {
            DispatchQueue.main.async { NotificationService.shared.onOpenReport?(reportID) }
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
