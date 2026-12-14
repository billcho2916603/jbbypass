import Foundation

/// DSH web bundles used by dsh-mobile 0.8.x / DSH desktop 0.2.x contain regex lookbehind
/// and class static blocks. WebKit only parses those constructs starting with iOS / iPadOS 16.4.
/// Older systems report the page's own `syntax_error` boot notice before DSH can render.
enum PlatformCompatibility {
    static let minimumWebKitVersion = OperatingSystemVersion(majorVersion: 16, minorVersion: 4, patchVersion: 0)
    static let minimumWebKitDescription = "iOS / iPadOS 16.4"

    static var currentSystemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }

    static var isWebKitCompatible: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(minimumWebKitVersion)
    }

    static var diagnosticSummary: String {
        if isWebKitCompatible {
            return "iOS \(currentSystemVersion)，满足网页界面要求（\(minimumWebKitDescription)+）"
        }
        return "iOS \(currentSystemVersion)，低于 DSH 网页界面要求的 \(minimumWebKitDescription)"
    }
}
