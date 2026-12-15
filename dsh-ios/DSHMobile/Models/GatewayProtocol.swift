import Foundation

struct GatewayError: Error, LocalizedError, Equatable {
    let code: String
    let status: Int?
    let detail: String?

    init(code: String, status: Int? = nil, detail: String? = nil) {
        self.code = code
        self.status = status
        self.detail = detail
    }

    var errorDescription: String? { GatewayError.message(for: code) }

    /// Only a rejected device credential marks the local pairing as unusable.
    var invalidatesDevice: Bool {
        ["authentication_failed", "device_revoked", "device_expired"].contains(code)
    }

    static func message(for code: String) -> String {
        switch code {
        case "authentication_failed":
            return "配对已失效或配对码已过期，请在电脑端重新生成配对二维码。"
        case "device_revoked":
            return "这台设备已在电脑端被移除，请重新配对。"
        case "device_expired":
            return "这台设备的授权已过期，请重新配对。"
        case "forbidden":
            return "电脑驳回了请求。请确认手机在受信任的网络中，并重新生成配对链接。"
        case "source_network_untrusted":
            return "当前手机网络不在电脑的信任范围内。请连接同一 Wi-Fi，或在电脑端「额外允许的来源网段」中加入本网络。"
        case "device_limit":
            return "电脑上已配对的设备数量达到上限，请先在电脑端移除不用的设备，再生成新的配对码。"
        case "rate_limited":
            return "操作过于频繁，请稍等片刻后重试。"
        case "ca_missing":
            return "电脑没有提供私有 CA 证书，缺少验证这条配对链接的依据。"
        case "ca_fingerprint_mismatch":
            return "电脑返回的 CA 证书指纹与配对链接不一致，已中止配对。"
        case "tls_failed":
            return "HTTPS 证书校验失败。请确认电脑地址没有变化，且网络中没有证书拦截。"
        case "network":
            return "连接不上电脑。请确认手机和电脑在同一网络，并且电脑端已开启局域网访问。"
        case "timeout":
            return "连接电脑超时，请检查网络后重试。"
        case "unavailable":
            return "电脑端服务暂时不可用，请确认 dsh-mobile 插件已启动。"
        case "invalid_response":
            return "电脑返回了不可识别的数据。"
        case "identity_mismatch":
            return "电脑身份与配对记录不一致，可能连接到了另一台电脑。"
        case "payload_too_large":
            return "文件超过 8 MiB 限制，请换一个更小的文件。"
        case "unsupported":
            return "此功能在当前设备上不可用。"
        case "cancelled":
            return "已取消。"
        case "busy":
            return "上一个操作尚未完成，请稍候。"
        case "permission_denied", "denied":
            return "未获得所需权限，请在系统设置中允许。"
        case "bad_message":
            return "无效的原生请求。"
        case "failed":
            return "操作失败，请重试。"
        default:
            return "操作失败（\(code)）。"
        }
    }
}

struct CAFetchResult: Equatable {
    let caDER: Data?
    let instanceId: String?
    let usesPinnedCA: Bool

    static let systemTrust = CAFetchResult(caDER: nil, instanceId: nil, usesPinnedCA: false)
}

struct NativePairResponse: Decodable {
    let instanceId: String
    let installationId: String?
    let deviceId: String
    let deviceToken: String
    let deviceExpiresAt: Double
    let sessionToken: String
    let csrfToken: String
    let sessionExpiresAt: Double

    func validated() throws -> NativePairResponse {
        guard isValidHex(instanceId, count: 64),
              isValidHex(deviceId, count: 32),
              isOpaqueToken(deviceToken),
              isOpaqueToken(sessionToken),
              isOpaqueToken(csrfToken),
              deviceExpiresAt.isFinite, sessionExpiresAt.isFinite,
              deviceExpiresAt > 0, sessionExpiresAt > 0 else {
            throw GatewayError(code: "invalid_response")
        }
        if let installationId {
            guard !installationId.isEmpty, installationId.count <= 128 else {
                throw GatewayError(code: "invalid_response")
            }
        }
        return self
    }
}

struct NativeRenewResponse: Decodable {
    let instanceId: String
    let installationId: String?
    let deviceId: String
    let sessionToken: String
    let csrfToken: String
    let sessionExpiresAt: Double

    func validated() throws -> NativeRenewResponse {
        guard isValidHex(instanceId, count: 64),
              isValidHex(deviceId, count: 32),
              isOpaqueToken(sessionToken),
              isOpaqueToken(csrfToken),
              sessionExpiresAt.isFinite, sessionExpiresAt > 0 else {
            throw GatewayError(code: "invalid_response")
        }
        if let installationId {
            guard !installationId.isEmpty, installationId.count <= 128 else {
                throw GatewayError(code: "invalid_response")
            }
        }
        return self
    }
}

struct NativeProbeResponse: Decodable {
    let instanceId: String
    let installationId: String?
    let deviceId: String
    let deviceExpiresAt: Double

    func validated() throws -> NativeProbeResponse {
        guard isValidHex(instanceId, count: 64),
              isValidHex(deviceId, count: 32),
              deviceExpiresAt.isFinite, deviceExpiresAt > 0 else {
            throw GatewayError(code: "invalid_response")
        }
        if let installationId {
            guard !installationId.isEmpty, installationId.count <= 128 else {
                throw GatewayError(code: "invalid_response")
            }
        }
        return self
    }
}
