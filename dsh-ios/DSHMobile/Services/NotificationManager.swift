import Foundation
import UIKit
import UserNotifications

/// Local notifications requested by the web client through the native bridge.
/// iOS does not allow the Android foreground dataSync service, so capabilities do not advertise
/// notification.background.*; the page falls back to notification.notify while it is alive.
@MainActor
final class NotificationManager {
    static let shared = NotificationManager()
    private init() {}

    func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert, .sound, .badge])
            } catch {
                return false
            }
        @unknown default:
            return false
        }
    }

    func post(deviceID: UUID, title: String, body: String, tag: String?, navigate: String?) async throws {
        let allowed = await requestAuthorization()
        guard allowed else { throw GatewayError(code: "permission_denied") }

        let content = UNMutableNotificationContent()
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        content.title = cleanTitle.isEmpty ? "DeepSeek Harness" : String(cleanTitle.prefix(200))
        content.body = String(cleanBody.prefix(1000))
        content.sound = .default

        var info: [String: Any] = ["deviceID": deviceID.uuidString]
        if let route = NotificationRouter.sanitizedRoute(navigate) {
            info["navigate"] = route
        }
        content.userInfo = info

        let identifier: String
        if let tag, !tag.isEmpty, tag.count <= 128 {
            identifier = "dsh-task-" + tag
        } else {
            identifier = "dsh-task-" + UUID().uuidString
        }

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            throw GatewayError(code: "failed")
        }
    }

    /// Request permission when undecided; open the system Settings page when already denied.
    func handleSettingsRequest() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            let granted = await requestAuthorization()
            if !granted { openSystemSettings() }
            return granted
        case .denied:
            openSystemSettings()
            return false
        default:
            return true
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }
}
