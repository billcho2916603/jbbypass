import Foundation

/// Implements the native pairing exchange observed in the Android client and dsh-mobile gateway:
/// 1. Fetch /mobile-access/ca.cer without credentials (when a private CA is expected).
/// 2. Verify SHA-256(DER) equals the pairing link's instanceId and pin it.
/// 3. POST /mobile-access/auth/native-pair with Origin + installation-id capability.
/// 4. Bind the returned native instanceId to the link/CA before persisting anything.
enum PairingService {
    static func pair(link: PairingLink, label: String) async throws -> PairedDevice {
        guard let cleanName = normalizedDeviceName(label) else {
            throw GatewayError(code: "bad_message", detail: "设备名称需为 1–64 个字符")
        }

        let ca: CAFetchResult
        if link.requiresPinnedCA || link.preferPinnedCA {
            ca = try await GatewayClient.fetchCA(
                origin: link.origin,
                host: link.host,
                port: link.port,
                expectedInstanceId: link.expectedInstanceId,
                requiresPinnedCA: link.requiresPinnedCA
            )
        } else {
            ca = .systemTrust
        }

        if link.requiresPinnedCA && !ca.usesPinnedCA {
            throw GatewayError(code: "ca_missing")
        }
        if let expected = link.expectedInstanceId, let fingerprint = ca.instanceId, fingerprint != expected {
            throw GatewayError(code: "ca_fingerprint_mismatch")
        }

        let target = GatewayTarget(
            origin: link.origin,
            host: link.host,
            port: link.port,
            pinnedCADER: ca.caDER,
            usesPinnedCA: ca.usesPinnedCA
        )
        let pair = try await GatewayClient.nativePair(target: target, token: link.token, label: cleanName)

        if let expected = link.expectedInstanceId, pair.instanceId != expected {
            throw GatewayError(code: "identity_mismatch")
        }
        if let caInstance = ca.instanceId, pair.instanceId != caInstance {
            throw GatewayError(code: "identity_mismatch")
        }

        return PairedDevice.make(name: cleanName, link: link, pair: pair, ca: ca)
    }
}
