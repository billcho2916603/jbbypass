import Foundation

enum PairingLinkError: LocalizedError, Equatable {
    case empty
    case insecureScheme
    case invalidURL
    case unsupportedPath
    case missingCredentials
    case unsupportedFormat
    case missingServer
    case invalidServer
    case invalidKey

    var errorDescription: String? {
        switch self {
        case .empty:
            return "请粘贴配对链接，或输入电脑地址和配对密钥。"
        case .insecureScheme:
            return "配对地址必须使用 https://。"
        case .invalidURL:
            return "配对链接格式不正确。"
        case .unsupportedPath:
            return "这不是 DSH 移动访问的配对链接（路径应为 /mobile-access/pair）。"
        case .missingCredentials:
            return "配对链接缺少一次性密钥，请在电脑端重新生成二维码或配对链接。"
        case .unsupportedFormat:
            return "这条配对链接不可识别。请使用电脑端「局域网访问」生成的最新二维码或配对链接。"
        case .missingServer:
            return "这是 App 配对密钥，请同时在「手动配对」中填写电脑地址（例如 https://192.168.1.10:3443）。"
        case .invalidServer:
            return "电脑地址格式不正确，需要以 https:// 开头的完整地址。"
        case .invalidKey:
            return "配对密钥无效或已损坏。请在电脑端重新生成；以 dsh1. 或 dsh2. 开头的密钥用于 App。"
        }
    }
}

/// Parsed native pairing material. Nothing here is persisted before certificate verification succeeds.
struct PairingLink: Identifiable, Equatable {
    let origin: String
    let host: String
    let port: Int
    let token: String
    let expectedInstanceId: String?
    /// True for dsh2 keys: the gateway MUST offer a matching private CA and never fall back to public trust.
    let requiresPinnedCA: Bool
    /// True when a LAN/private CA should be attempted first; a 404 /ca.cer falls back to public trust unless requiresPinnedCA.
    let preferPinnedCA: Bool
    let rawValue: String

    var id: String { "\(origin)|\(token)" }

    var hostDisplay: String {
        let literal = hostLiteral(host)
        return port == 443 ? literal : "\(literal):\(port)"
    }

    var methodLabel: String {
        if requiresPinnedCA { return "私有 CA 固定" }
        if preferPinnedCA { return "自动校验（优先固定私有 CA）" }
        return "系统 HTTPS 信任"
    }

    /// Returns a copy that reaches the same gateway through another port (compatibility proxy).
    func withPort(_ newPort: Int) -> PairingLink {
        guard newPort != port else { return self }
        return PairingLink(
            origin: originString(scheme: "https", host: host, port: newPort),
            host: host,
            port: newPort,
            token: token,
            expectedInstanceId: expectedInstanceId,
            requiresPinnedCA: requiresPinnedCA,
            preferPinnedCA: preferPinnedCA,
            rawValue: rawValue
        )
    }
}

enum PairingLinkParser {
    /// Accepts:
    /// - https://HOST[:PORT]/mobile-access/pair#instance=<64 hex>&token=<43 base64url>
    /// - https://HOST[:PORT]/mobile-access/pair#key=dsh2.<64 hex>.<43 base64url> (and dsh1 for compatibility)
    /// - dsh1.<64 hex>.<43> / dsh2.<64 hex>.<43> together with a server address
    /// - a raw 43-character pairing token together with a server address
    static func parse(_ rawInput: String, serverAddress: String? = nil) throws -> PairingLink {
        let raw = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw PairingLinkError.empty }

        if raw.contains("://") {
            return try parseURL(raw)
        }

        if raw.hasPrefix("dsh1.") || raw.hasPrefix("dsh2.") {
            let key = try parseAppKey(raw)
            let server = try requireServer(serverAddress)
            return PairingLink(
                origin: server.origin,
                host: server.host,
                port: server.port,
                token: key.token,
                expectedInstanceId: key.instanceId,
                requiresPinnedCA: key.requiresPinnedCA,
                preferPinnedCA: true,
                rawValue: raw
            )
        }

        if isPairingToken(raw) {
            let server = try requireServer(serverAddress)
            // A bare browser pairing code carries no instanceId to authenticate a private CA.
            // Only a system-trusted HTTPS origin is safe here; app keys and QR links carry the fingerprint.
            return PairingLink(
                origin: server.origin,
                host: server.host,
                port: server.port,
                token: raw,
                expectedInstanceId: nil,
                requiresPinnedCA: false,
                preferPinnedCA: false,
                rawValue: raw
            )
        }

        throw PairingLinkError.invalidKey
    }

    private struct ParsedKey {
        let instanceId: String
        let token: String
        let requiresPinnedCA: Bool
    }

    private struct ParsedServer {
        let origin: String
        let host: String
        let port: Int
    }

    private static func parseURL(_ raw: String) throws -> PairingLink {
        guard let components = URLComponents(string: raw) else { throw PairingLinkError.invalidURL }
        guard let scheme = components.scheme?.lowercased(), !scheme.isEmpty else { throw PairingLinkError.invalidURL }
        guard scheme == "https" else { throw PairingLinkError.insecureScheme }
        guard components.user == nil, components.password == nil else { throw PairingLinkError.invalidURL }
        guard let host = components.host, !host.isEmpty else { throw PairingLinkError.invalidURL }
        guard components.query == nil else { throw PairingLinkError.invalidURL }
        guard components.path == "/mobile-access/pair" else { throw PairingLinkError.unsupportedPath }
        guard let fragment = components.fragment, !fragment.isEmpty else { throw PairingLinkError.missingCredentials }

        let port = components.port ?? 443
        guard port > 0, port <= 65_535 else { throw PairingLinkError.invalidURL }
        let normalizedHost = normalizedHostKey(host)
        guard !normalizedHost.isEmpty else { throw PairingLinkError.invalidURL }
        let origin = originString(scheme: "https", host: normalizedHost, port: port)

        let parts = fragment.split(separator: "&", omittingEmptySubsequences: false).map(String.init)

        if parts.count == 2, parts[0].hasPrefix("instance="), parts[1].hasPrefix("token=") {
            let instanceId = String(parts[0].dropFirst("instance=".count))
            let token = String(parts[1].dropFirst("token=".count))
            guard isValidHex(instanceId, count: 64), isPairingToken(token) else { throw PairingLinkError.invalidKey }
            return PairingLink(
                origin: origin,
                host: normalizedHost,
                port: port,
                token: token,
                expectedInstanceId: instanceId,
                requiresPinnedCA: false,
                preferPinnedCA: true,
                rawValue: raw
            )
        }

        if parts.count == 1, parts[0].hasPrefix("key=") {
            let key = try parseAppKey(String(parts[0].dropFirst("key=".count)))
            return PairingLink(
                origin: origin,
                host: normalizedHost,
                port: port,
                token: key.token,
                expectedInstanceId: key.instanceId,
                requiresPinnedCA: key.requiresPinnedCA,
                preferPinnedCA: true,
                rawValue: raw
            )
        }

        throw PairingLinkError.unsupportedFormat
    }

    private static func parseAppKey(_ raw: String) throws -> ParsedKey {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == "dsh1" || parts[0] == "dsh2" else { throw PairingLinkError.invalidKey }
        let instanceId = parts[1]
        let token = parts[2]
        guard isValidHex(instanceId, count: 64), isPairingToken(token) else { throw PairingLinkError.invalidKey }
        return ParsedKey(instanceId: instanceId, token: token, requiresPinnedCA: parts[0] == "dsh2")
    }

    private static func requireServer(_ input: String?) throws -> ParsedServer {
        guard let input, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PairingLinkError.missingServer
        }
        return try parseServer(input)
    }

    private static func parseServer(_ input: String) throws -> ParsedServer {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let components = URLComponents(string: text) else { throw PairingLinkError.invalidServer }
        guard components.scheme?.lowercased() == "https" else { throw PairingLinkError.invalidServer }
        guard components.user == nil, components.password == nil else { throw PairingLinkError.invalidServer }
        guard components.query == nil, components.fragment == nil else { throw PairingLinkError.invalidServer }
        guard let host = components.host, !host.isEmpty else { throw PairingLinkError.invalidServer }
        guard components.path.isEmpty || components.path == "/" else { throw PairingLinkError.invalidServer }
        let port = components.port ?? 443
        guard port > 0, port <= 65_535 else { throw PairingLinkError.invalidServer }
        let normalizedHost = normalizedHostKey(host)
        guard !normalizedHost.isEmpty else { throw PairingLinkError.invalidServer }
        return ParsedServer(
            origin: originString(scheme: "https", host: normalizedHost, port: port),
            host: normalizedHost,
            port: port
        )
    }
}
