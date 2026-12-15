import Foundation

/// DSH web bundles used by dsh-mobile 0.8.x / DSH desktop 0.2.x contain regex lookbehind
/// and class static blocks. WebKit only parses those constructs starting with iOS / iPadOS 16.4.
/// On older systems the app can transparently use the computer-side compatibility proxy
/// (dsh-compat-proxy), which lowers those constructs for Safari 16.1 and rewrites Origin.
enum PlatformCompatibility {
    static let minimumWebKitVersion = OperatingSystemVersion(majorVersion: 16, minorVersion: 4, patchVersion: 0)
    static let minimumWebKitDescription = "iOS / iPadOS 16.4"

    /// Default port of the computer-side compatibility proxy (dsh-compat-proxy).
    static let compatibilityProxyPort = 3444
    /// Local LAN gateway port that the compatibility proxy forwards to.
    static let defaultGatewayPort = 3443
    /// Marker returned by GET /__dsh_compat_proxy__/health.
    static let compatibilityProxyService = "dsh-mobile-compat-proxy"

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
        return "iOS \(currentSystemVersion)，自动使用电脑端兼容代理（端口 \(compatibilityProxyPort)）"
    }
}

/// Body returned by the compatibility proxy health endpoint.
struct CompatibilityProxyInfo: Decodable {
    let ok: Bool
    let service: String
    let upstreamOrigin: String?
}
