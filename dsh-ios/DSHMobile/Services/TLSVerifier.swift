import Foundation
import Security
import CryptoKit

/// Certificate evaluation for both URLSession and WKWebView challenges.
/// A pinned device trusts exactly one CA certificate (plus system validity and hostname checks),
/// never the public trust store.
enum TLSVerifier {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func certificate(fromDER data: Data) -> SecCertificate? {
        SecCertificateCreateWithData(nil, data as CFData)
    }

    /// Evaluates the server chain. When pinnedCADER is present the certificate is the only anchor.
    static func evaluate(serverTrust: SecTrust, host: String, port: Int, pinnedCADER: Data?) -> Bool {
        guard SecTrustGetCertificateCount(serverTrust) > 0 else { return false }
        let policy = SecPolicyCreateSSL(true, host as CFString)
        SecTrustSetPolicies(serverTrust, policy)

        if let pinnedCADER {
            guard let anchor = certificate(fromDER: pinnedCADER) else { return false }
            guard SecTrustSetAnchorCertificates(serverTrust, [anchor] as CFArray) == errSecSuccess else { return false }
            guard SecTrustSetAnchorCertificatesOnly(serverTrust, true) == errSecSuccess else { return false }
            SecTrustSetNetworkFetchAllowed(serverTrust, false)
            var error: CFError?
            return SecTrustEvaluateWithError(serverTrust, &error)
        }

        SecTrustSetNetworkFetchAllowed(serverTrust, false)
        var error: CFError?
        return SecTrustEvaluateWithError(serverTrust, &error)
    }

    /// Validates a freshly downloaded /mobile-access/ca.cer before it is pinned.
    /// Returns the certificate SHA-256 fingerprint, or nil when the bytes are unusable or mismatch.
    static func validateCADER(_ data: Data, expectedInstanceId: String?) -> String? {
        guard !data.isEmpty, data.count <= 16_384 else { return nil }
        guard let certificate = certificate(fromDER: data) else { return nil }
        let fingerprint = sha256Hex(data)
        if let expectedInstanceId, fingerprint != expectedInstanceId { return nil }

        // The Security framework must be able to use this certificate as an anchor.
        // The following TLS handshake with this CA as the only anchor proves possession
        // of the matching private key and a leaf certificate for the saved origin.
        var trust: SecTrust?
        let status = SecTrustCreateWithCertificates([certificate] as CFArray, SecPolicyCreateBasicX509(), &trust)
        guard status == errSecSuccess, let trust else { return nil }
        SecTrustSetAnchorCertificates(trust, [certificate] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        SecTrustSetNetworkFetchAllowed(trust, false)
        var error: CFError?
        guard SecTrustEvaluateWithError(trust, &error) else { return nil }
        return fingerprint
    }
}
