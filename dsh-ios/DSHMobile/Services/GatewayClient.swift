import Foundation

struct GatewayTarget: Equatable {
    let origin: String
    let host: String
    let port: Int
    let pinnedCADER: Data?
    let usesPinnedCA: Bool

    static func from(device: PairedDevice) -> GatewayTarget {
        GatewayTarget(
            origin: device.origin,
            host: device.host,
            port: device.port,
            pinnedCADER: device.usesPinnedCA ? device.pinnedCADER : nil,
            usesPinnedCA: device.usesPinnedCA
        )
    }
}

/// URLSession delegate enforcing exact-origin redirects and, for pinned gateways, private-CA trust.
final class GatewayURLSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    private let host: String
    private let port: Int
    private let pinnedCADER: Data?
    private let bootstrap: Bool

    init(host: String, port: Int, pinnedCADER: Data?, bootstrap: Bool) {
        self.host = normalizedHostKey(host)
        self.port = port
        self.pinnedCADER = pinnedCADER
        self.bootstrap = bootstrap
    }

    private func isExpectedOrigin(_ url: URL?) -> Bool {
        guard let url,
              let scheme = url.scheme?.lowercased(), scheme == "https",
              let urlHost = url.host?.lowercased() else { return false }
        return normalizedHostKey(urlHost) == host && effectivePort(url.port) == port
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler: completionHandler)
    }

    private func handle(_ challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        let challengeHost = normalizedHostKey(space.host)
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust,
              challengeHost == host,
              effectivePort(space.port) == port else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        if bootstrap {
            // Bootstrap only fetches /mobile-access/ca.cer and carries no credentials.
            // The returned certificate must still match the link's instanceId fingerprint.
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }

        if let pinnedCADER {
            let accepted = TLSVerifier.evaluate(serverTrust: trust, host: challengeHost, port: port, pinnedCADER: pinnedCADER)
            completionHandler(accepted ? .useCredential : .cancelAuthenticationChallenge, accepted ? URLCredential(trust: trust) : nil)
            return
        }

        completionHandler(.performDefaultHandling, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(isExpectedOrigin(request.url) ? request : nil)
    }
}

enum GatewayClient {
    private static let jsonLimit = 64 * 1024
    private static let caLimit = 16 * 1024
    private static let userAgent: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "DSHMobile-iOS/\(version) (iPhone; iOS)"
    }()

    // MARK: - Pairing CA discovery

    /// Fetches /mobile-access/ca.cer over an unauthenticated bootstrap connection.
    /// - A valid, fingerprint-matching CA is pinned.
    /// - A 404 falls back to public/system trust unless the pairing key requires a private CA.
    static func fetchCA(
        origin: String,
        host: String,
        port: Int,
        expectedInstanceId: String?,
        requiresPinnedCA: Bool
    ) async throws -> CAFetchResult {
        guard let url = URL(string: origin + "/mobile-access/ca.cer") else {
            throw GatewayError(code: "invalid_response")
        }
        let delegate = GatewayURLSessionDelegate(host: host, port: port, pinnedCADER: nil, bootstrap: true)
        let session = makeSession(delegate: delegate, timeout: 10)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 10
        request.setValue("application/pkix-cert, application/x-x509-ca-cert", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw mapURLError(error)
        }
        guard let http = response as? HTTPURLResponse else { throw GatewayError(code: "invalid_response") }

        if http.statusCode == 404 {
            if requiresPinnedCA { throw GatewayError(code: "ca_missing", status: 404) }
            return .systemTrust
        }
        guard http.statusCode == 200 else {
            if http.statusCode == 403 { throw GatewayError(code: "forbidden", status: 403) }
            throw GatewayError(code: "unavailable", status: http.statusCode)
        }
        guard !data.isEmpty, data.count <= caLimit else {
            throw GatewayError(code: "ca_fingerprint_mismatch")
        }
        guard let fingerprint = TLSVerifier.validateCADER(data, expectedInstanceId: expectedInstanceId) else {
            throw GatewayError(code: "ca_fingerprint_mismatch")
        }
        return CAFetchResult(caDER: data, instanceId: fingerprint, usesPinnedCA: true)
    }

    // MARK: - Compatibility proxy discovery

    private static func normalizedOriginKey(_ value: String) -> String {
        guard let components = URLComponents(string: value), let host = components.host else {
            return value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        return originString(scheme: "https", host: normalizedHostKey(host), port: effectivePort(components.port))
    }

    /// Probes the computer-side legacy WebKit compatibility proxy on port 3444.
    /// Only returns a port when the health marker is present AND it forwards to the
    /// expected gateway origin. The connection is a bootstrap probe (the proxy uses
    /// the same private CA that pairing later pins by instanceId).
    static func probeCompatibilityProxy(host: String, expectedUpstreamOrigin: String) async -> Int? {
        let proxyPort = PlatformCompatibility.compatibilityProxyPort
        let hostKey = normalizedHostKey(host)
        guard let url = URL(string: "https://\(hostLiteral(hostKey)):\(proxyPort)/__dsh_compat_proxy__/health") else {
            return nil
        }
        let delegate = GatewayURLSessionDelegate(host: hostKey, port: proxyPort, pinnedCADER: nil, bootstrap: true)
        let session = makeSession(delegate: delegate, timeout: 3)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 3
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 4096,
                  let info = try? JSONDecoder().decode(CompatibilityProxyInfo.self, from: data),
                  info.ok,
                  info.service == PlatformCompatibility.compatibilityProxyService,
                  let upstream = info.upstreamOrigin,
                  normalizedOriginKey(upstream) == normalizedOriginKey(expectedUpstreamOrigin) else {
                return nil
            }
            return proxyPort
        } catch {
            return nil
        }
    }

    // MARK: - Native auth API

    static func nativePair(target: GatewayTarget, token: String, label: String) async throws -> NativePairResponse {
        let body: [String: Any] = ["token": token, "label": label]
        let (data, _) = try await requestJSON(
            target: target,
            method: "POST",
            path: "/mobile-access/auth/native-pair",
            body: body,
            timeout: 15
        )
        return try decode(NativePairResponse.self, from: data).validated()
    }

    static func nativeRenew(device: PairedDevice) async throws -> NativeRenewResponse {
        let target = GatewayTarget.from(device: device)
        let (data, _) = try await requestJSON(
            target: target,
            method: "POST",
            path: "/mobile-access/auth/native-renew",
            body: ["deviceToken": device.deviceToken],
            timeout: 15
        )
        let response = try decode(NativeRenewResponse.self, from: data).validated()
        guard response.instanceId == device.instanceId, response.deviceId == device.deviceId else {
            throw GatewayError(code: "identity_mismatch")
        }
        if let incoming = response.installationId, let existing = device.installationId, incoming != existing {
            throw GatewayError(code: "identity_mismatch")
        }
        return response
    }

    static func nativeProbe(device: PairedDevice) async throws -> NativeProbeResponse {
        let target = GatewayTarget.from(device: device)
        let (data, _) = try await requestJSON(
            target: target,
            method: "POST",
            path: "/mobile-access/auth/native-probe",
            body: ["deviceToken": device.deviceToken],
            timeout: 12
        )
        let response = try decode(NativeProbeResponse.self, from: data).validated()
        guard response.instanceId == device.instanceId, response.deviceId == device.deviceId else {
            throw GatewayError(code: "identity_mismatch")
        }
        if let incoming = response.installationId, let existing = device.installationId, incoming != existing {
            throw GatewayError(code: "identity_mismatch")
        }
        return response
    }

    // MARK: - Transport helpers

    private static func makeSession(delegate: URLSessionDelegate, timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    private static func requestJSON(
        target: GatewayTarget,
        method: String,
        path: String,
        body: [String: Any],
        timeout: TimeInterval
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: target.origin + path) else {
            throw GatewayError(code: "invalid_response")
        }
        if target.usesPinnedCA && target.pinnedCADER == nil {
            throw GatewayError(code: "ca_missing")
        }

        let delegate = GatewayURLSessionDelegate(
            host: target.host,
            port: target.port,
            pinnedCADER: target.usesPinnedCA ? target.pinnedCADER : nil,
            bootstrap: false
        )
        let session = makeSession(delegate: delegate, timeout: timeout)
        defer { session.finishTasksAndInvalidate() }

        let payload: Data
        do {
            payload = try JSONSerialization.data(withJSONObject: body, options: [])
        } catch {
            throw GatewayError(code: "bad_message")
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = payload
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(target.origin, forHTTPHeaderField: "Origin")
        request.setValue("installation-id", forHTTPHeaderField: "x-dsh-mobile-capabilities")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw mapURLError(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw GatewayError(code: "invalid_response")
        }
        guard data.count <= jsonLimit else {
            throw GatewayError(code: "invalid_response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw GatewayError(code: parseErrorCode(data), status: http.statusCode)
        }
        return (data, http)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GatewayError(code: "invalid_response")
        }
    }

    private static func parseErrorCode(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = object["error"] as? String,
              !code.isEmpty, code.count <= 64 else {
            return "failed"
        }
        return code
    }

    static func mapURLError(_ error: Error) -> GatewayError {
        if error is CancellationError { return GatewayError(code: "cancelled") }
        if let gateway = error as? GatewayError { return gateway }
        guard let urlError = error as? URLError else {
            return GatewayError(code: "network", detail: error.localizedDescription)
        }
        switch urlError.code {
        case .cancelled:
            return GatewayError(code: "cancelled")
        case .timedOut:
            return GatewayError(code: "timeout")
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired,
             .secureConnectionFailed:
            return GatewayError(code: "tls_failed", detail: urlError.localizedDescription)
        case .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet, .cannotFindHost,
             .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed, .callIsActive:
            return GatewayError(code: "network", detail: urlError.localizedDescription)
        default:
            return GatewayError(code: "network", detail: urlError.localizedDescription)
        }
    }
}
