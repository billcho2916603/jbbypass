import UIKit
import UniformTypeIdentifiers

/// UIKit presentation helpers used from the main-actor web coordinator and SwiftUI views.
@MainActor
enum UIKitHelpers {
    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap { $0.windows }
        guard var controller = windows.first(where: { $0.isKeyWindow })?.rootViewController ?? windows.first?.rootViewController else {
            return nil
        }
        while let presented = controller.presentedViewController, !presented.isBeingDismissed {
            controller = presented
        }
        if let navigation = controller as? UINavigationController, let visible = navigation.visibleViewController {
            controller = visible
        } else if let tab = controller as? UITabBarController, let selected = tab.selectedViewController {
            controller = selected
        }
        return controller
    }

    static func presentShare(items: [Any], from presenter: UIViewController? = nil) {
        guard !items.isEmpty, let host = presenter ?? topViewController() else { return }
        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = host.view
            popover.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        host.present(activity, animated: true)
    }

    static func showAlert(title: String, message: String, from presenter: UIViewController? = nil) {
        guard let host = presenter ?? topViewController() else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        host.present(alert, animated: true)
    }

    static func contentTypes(forMIMETypes raw: [String]) -> [UTType] {
        var result: [UTType] = []
        for rawType in raw {
            let type = rawType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if type.isEmpty || type == "*/*" || type == "*" { return [.item] }
            if type.hasSuffix("/*") {
                switch type {
                case "image/*": result.append(.image)
                case "audio/*": result.append(.audio)
                case "video/*": result.append(.movie)
                case "text/*": result.append(.text)
                default: return [.item]
                }
            } else if let utType = UTType(mimeType: type) {
                result.append(utType)
            } else if let extType = UTType(filenameExtension: type) {
                result.append(extType)
            }
        }
        return result.isEmpty ? [.item] : result
    }
}
