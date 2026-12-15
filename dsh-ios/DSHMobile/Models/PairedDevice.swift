import Foundation

enum ConnectionKind: String, Codable {
    case lan
    case privateRemote
    case remote

    var label: String {
        switch self {
        case .lan: return "局域网"
        case .privateRemote: return "私有 CA"
        case .remote: return "远程"
        }
    }
}

/// A paired computer. The whole record, including tokens and pinned CA, is stored in the Keychain.
struct PairedDevice: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var origin: String
    var host: String
    var port: Int
    var instanceId: String
    var installationId: String?
    var deviceId: String
    var deviceToken: String
    var deviceExpiresAt: Date
    var sessionToken: String
    var csrfToken: String
    var sessionExpiresAt: Date
    var pinnedCADER: Data?
    var usesPinnedCA: Bool
    var connectionKind: ConnectionKind
    var displayScalePercent: Int
    var createdAt: Date
    var lastUsedAt: Date
    var lastRenewedAt: Date?
    var invalidReason: String?

    var isInvalid: Bool { invalidReason != nil }

    /// Address shown to the user without the scheme.
    var displayAddress: String {
        origin.replacingOccurrences(of: "https://", with: "")
    }

    var shortInstanceId: String { String(instanceId.prefix(8)) }

    var hasUsableSession: Bool {
        !isInvalid && sessionExpiresAt > Date().addingTimeInterval(5)
    }

    static func make(
        id: UUID = UUID(),
        name: String,
        link: PairingLink,
        pair: NativePairResponse,
        ca: CAFetchResult,
        now: Date = Date()
    ) -> PairedDevice {
        let kind: ConnectionKind
        if ca.usesPinnedCA {
            kind = isLocalNetworkHost(link.host) ? .lan : .privateRemote
        } else {
            kind = .remote
        }
        return PairedDevice(
            id: id,
            name: name,
            origin: link.origin,
            host: link.host,
            port: link.port,
            instanceId: pair.instanceId,
            installationId: pair.installationId,
            deviceId: pair.deviceId,
            deviceToken: pair.deviceToken,
            deviceExpiresAt: dateFromMilliseconds(pair.deviceExpiresAt),
            sessionToken: pair.sessionToken,
            csrfToken: pair.csrfToken,
            sessionExpiresAt: dateFromMilliseconds(pair.sessionExpiresAt),
            pinnedCADER: ca.caDER,
            usesPinnedCA: ca.usesPinnedCA,
            connectionKind: kind,
            displayScalePercent: 100,
            createdAt: now,
            lastUsedAt: now,
            lastRenewedAt: now,
            invalidReason: nil
        )
    }

    /// Merge a native-renew response. Returns nil when the gateway identity changed.
    func applyingRenewal(_ response: NativeRenewResponse, now: Date = Date()) -> PairedDevice? {
        guard response.instanceId == instanceId, response.deviceId == deviceId else { return nil }
        if let incoming = response.installationId {
            guard incoming.count <= 128 else { return nil }
            if let existing = installationId, existing != incoming { return nil }
        }
        var next = self
        next.sessionToken = response.sessionToken
        next.csrfToken = response.csrfToken
        next.sessionExpiresAt = dateFromMilliseconds(response.sessionExpiresAt)
        next.lastRenewedAt = now
        next.lastUsedAt = now
        next.invalidReason = nil
        if let incoming = response.installationId { next.installationId = incoming }
        return next
    }

    /// Merge a native-probe response. Returns nil when the gateway identity changed.
    func applyingProbe(_ response: NativeProbeResponse) -> PairedDevice? {
        guard response.instanceId == instanceId, response.deviceId == deviceId else { return nil }
        if let incoming = response.installationId {
            guard incoming.count <= 128 else { return nil }
            if let existing = installationId, existing != incoming { return nil }
        }
        var next = self
        next.deviceExpiresAt = dateFromMilliseconds(response.deviceExpiresAt)
        next.invalidReason = nil
        if let incoming = response.installationId { next.installationId = incoming }
        return next
    }
}
