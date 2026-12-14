import Foundation
import WebKit

/// Installs the short-lived gateway session cookies into WebKit and clears site data on demand.
/// Cookie names and flags mirror dsh-mobile's browser-auth-cookies.ts and the Android WebView client.
@MainActor
enum WebCookieBridge {
    static let authCookieNames: Set<String> = [
        "dsh_ma_session", "dsh_ma_csrf",
        "__Host-dsh_ma_session", "__Host-dsh_ma_csrf",
        "dsh_ma_device", "__Host-dsh_ma_device_id"
    ]

    static func install(_ device: PairedDevice, into store: WKHTTPCookieStore) async {
        let host = device.host.lowercased()
        let existing = await allCookies(from: store)
        for cookie in existing where authCookieNames.contains(cookie.name) && normalizedDomain(cookie.domain) == host {
            await delete(cookie, from: store)
        }

        let expiry = device.sessionExpiresAt > Date().addingTimeInterval(1)
            ? device.sessionExpiresAt
            : Date().addingTimeInterval(60)
        let definitions: [(String, String, Bool)] = [
            ("dsh_ma_session", device.sessionToken, true),
            ("__Host-dsh_ma_session", device.sessionToken, true),
            ("dsh_ma_csrf", device.csrfToken, false),
            ("__Host-dsh_ma_csrf", device.csrfToken, false)
        ]
        for (name, value, httpOnly) in definitions {
            if let cookie = makeCookie(name: name, value: value, host: host, httpOnly: httpOnly, expires: expiry) {
                await setCookie(cookie, in: store)
            }
        }
    }

    static func clearAuthCookies(host: String, store: WKHTTPCookieStore) async {
        let target = host.lowercased()
        let existing = await allCookies(from: store)
        for cookie in existing where authCookieNames.contains(cookie.name) && normalizedDomain(cookie.domain) == target {
            await delete(cookie, from: store)
        }
    }

    /// Remove WebKit website data for one host and the app's auth cookies.
    static func clearSiteData(host: String) async {
        let store = WKWebsiteDataStore.default()
        let records = await dataRecords(for: store)
        let target = host.lowercased()
        let matching = records.filter { record in
            let name = record.displayName.lowercased()
            return name == target || name.hasSuffix("." + target) || target.hasSuffix("." + name)
        }
        if !matching.isEmpty {
            await removeData(store: store, records: matching)
        }
        await clearAuthCookies(host: target, store: store.httpCookieStore)
    }

    static func clearAllSiteData() async {
        let store = WKWebsiteDataStore.default()
        await removeAllData(store: store)
        let cookies = await allCookies(from: store.httpCookieStore)
        for cookie in cookies {
            await delete(cookie, from: store.httpCookieStore)
        }
    }

    // MARK: - Helpers

    private static func normalizedDomain(_ domain: String) -> String {
        domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    private static func makeCookie(name: String, value: String, host: String, httpOnly: Bool, expires: Date) -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: host,
            .path: "/",
            .version: 1,
            .secure: true,
            .expires: expires,
            HTTPCookiePropertyKey(rawValue: "HttpOnly"): httpOnly
        ]
        properties[HTTPCookiePropertyKey.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict
        if let cookie = HTTPCookie(properties: properties) { return cookie }

        // Some Foundation versions reject undocumented property keys. Retry with the required
        // fields only; the gateway still enforces CSRF through the token header.
        properties.removeValue(forKey: HTTPCookiePropertyKey(rawValue: "HttpOnly"))
        properties.removeValue(forKey: .sameSitePolicy)
        return HTTPCookie(properties: properties)
    }

    private static func allCookies(from store: WKHTTPCookieStore) async -> [HTTPCookie] {
        await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    private static func setCookie(_ cookie: HTTPCookie, in store: WKHTTPCookieStore) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            store.setCookie(cookie) {
                continuation.resume()
            }
        }
    }

    private static func delete(_ cookie: HTTPCookie, from store: WKHTTPCookieStore) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            store.deleteCookie(cookie) {
                continuation.resume()
            }
        }
    }

    private static func dataRecords(for store: WKWebsiteDataStore) async -> [WKWebsiteDataRecord] {
        await withCheckedContinuation { continuation in
            store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
                continuation.resume(returning: records)
            }
        }
    }

    private static func removeData(store: WKWebsiteDataStore, records: [WKWebsiteDataRecord]) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: records) {
                continuation.resume()
            }
        }
    }

    private static func removeAllData(store: WKWebsiteDataStore) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
                continuation.resume()
            }
        }
    }
}
