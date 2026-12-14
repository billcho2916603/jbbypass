import Foundation
import Combine

struct PendingNotificationRoute: Identifiable, Equatable {
    let id = UUID()
    let deviceID: UUID
    let path: String?
}

/// Bridges a tapped local notification (possibly from a cold launch) to the SwiftUI navigation stack.
final class NotificationRouter: ObservableObject {
    static let shared = NotificationRouter()
    @Published var pending: PendingNotificationRoute?

    private init() {}

    func open(deviceID: UUID, path: String?) {
        pending = PendingNotificationRoute(deviceID: deviceID, path: NotificationRouter.sanitizedRoute(path))
    }

    func consume() {
        pending = nil
    }

    /// Only same-origin absolute paths are accepted from notification payloads.
    static func sanitizedRoute(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw.count <= 280 else { return nil }
        guard raw.hasPrefix("/"), !raw.hasPrefix("//"), !raw.contains("\\") else { return nil }
        guard !raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return nil }
        guard let components = URLComponents(string: "https://dsh.invalid" + raw),
              components.scheme == "https",
              components.host == "dsh.invalid" else { return nil }
        return raw
    }
}
