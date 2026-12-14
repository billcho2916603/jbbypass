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

        // On iOS versions whose WebKit predates 16.4, transparently pair through the
        // computer-side compatibility proxy when it is running for this gateway.
        var effectiveLink = link
        if !PlatformCompatibility.isWebKitCompatible,
           link.preferPinnedCA,
           link.port == PlatformCompatibility.defaultGatewayPort,
           let proxyPort = await GatewayClient.probeCompatibilityProxy(host: link.host, expectedUpstreamOrigin: link.origin) {
            effectiveLink = link.withPort(proxyPort)
        }

        let ca: CAFetchResult
        if effectiveLink.requiresPinnedCA || effectiveLink.preferPinnedCA {
            ca = try await GatewayClient.fetchCA(
                origin: effectiveLink.origin,
                host: effectiveLink.host,
                port: effectiveLink.port,
                expectedInstanceId: effectiveLink.expectedInstanceId,
                requiresPinnedCA: effectiveLink.requiresPinnedCA
            )
        } else {
            ca = .systemTrust
        }

        if effectiveLink.requiresPinnedCA && !ca.usesPinnedCA {
            throw GatewayError(code: "ca_missing")
        }
        if let expected = effectiveLink.expectedInstanceId, let fingerprint = ca.instanceId, fingerprint != expected {
            throw GatewayError(code: "ca_fingerprint_mismatch")
        }

        let target = GatewayTarget(
            origin: effectiveLink.origin,
            host: effectiveLink.host,
            port: effectiveLink.port,
            pinnedCADER: ca.caDER,
            usesPinnedCA: ca.usesPinnedCA
        )
        let pair = try await GatewayClient.nativePair(target: target, token: effectiveLink.token, label: cleanName)

        if let expected = effectiveLink.expectedInstanceId, pair.instanceId != expected {
            throw GatewayError(code: "identity_mismatch")
        }
        if let caInstance = ca.instanceId, pair.instanceId != caInstance {
            throw GatewayError(code: "identity_mismatch")
        }

        return PairedDevice.make(name: cleanName, link: effectiveLink, pair: pair, ca: ca)
    }
}
