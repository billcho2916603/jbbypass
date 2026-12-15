import Foundation

/// Gateway timestamps are JavaScript epoch milliseconds.
func dateFromMilliseconds(_ value: Double) -> Date {
    Date(timeIntervalSince1970: value / 1000.0)
}

func millisecondsSince1970(_ date: Date) -> Double {
    date.timeIntervalSince1970 * 1000.0
}

func isValidHex(_ value: String, count: Int) -> Bool {
    guard value.count == count else { return false }
    return value.unicodeScalars.allSatisfy { scalar in
        (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 97 && scalar.value <= 102)
    }
}

/// Opaque gateway tokens use base64url without padding.
func isOpaqueToken(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 512 else { return false }
    return value.unicodeScalars.allSatisfy { scalar in
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 45 || v == 95
    }
}

func isPairingToken(_ value: String) -> Bool {
    value.count == 43 && isOpaqueToken(value)
}

func normalizedDeviceName(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    guard !trimmed.isEmpty, trimmed.count <= 64 else { return nil }
    guard !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return nil }
    return trimmed
}

func effectivePort(_ port: Int?) -> Int {
    guard let port, port > 0 else { return 443 }
    return port
}

/// Canonical host key: lowercase and without IPv6 brackets.
func normalizedHostKey(_ host: String) -> String {
    host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
}

func hostLiteral(_ host: String) -> String {
    let lower = host.lowercased()
    if lower.contains(":") && !lower.hasPrefix("[") { return "[\(lower)]" }
    return lower
}

func originString(scheme: String = "https", host: String, port: Int) -> String {
    let lowerScheme = scheme.lowercased()
    let literal = hostLiteral(host)
    let isDefaultPort = (lowerScheme == "https" && port == 443) || (lowerScheme == "http" && port == 80)
    return isDefaultPort ? "\(lowerScheme)://\(literal)" : "\(lowerScheme)://\(literal):\(port)"
}

func hostPortKey(scheme: String, host: String, port: Int) -> String {
    originString(scheme: scheme, host: host, port: port)
}

func isLocalNetworkHost(_ rawHost: String) -> Bool {
    let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".lan") || host.hasSuffix(".home") {
        return true
    }
    if host.hasPrefix("127.") || host.hasPrefix("10.") || host.hasPrefix("192.168.") || host.hasPrefix("169.254.") {
        return true
    }
    if host.hasPrefix("172.") {
        let parts = host.split(separator: ".")
        if parts.count == 4, let second = Int(parts[1]), (16...31).contains(second) {
            return true
        }
    }
    if host.contains(":") {
        return host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd")
    }
    return false
}

func friendlyRelativeTime(_ date: Date, now: Date = Date()) -> String {
    let seconds = max(0, now.timeIntervalSince(date))
    if seconds < 60 { return "刚刚" }
    if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前" }
    if seconds < 86_400 { return "\(Int(seconds / 3600)) 小时前" }
    if seconds < 86_400 * 30 { return "\(Int(seconds / 86_400)) 天前" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
}

func friendlyDateTime(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.dateFormat = "MM月dd日 HH:mm"
    return formatter.string(from: date)
}

func sanitizedFilename(_ raw: String, fallback: String = "download") -> String {
    let last = (raw as NSString).lastPathComponent
    let cleaned = last.unicodeScalars.filter { scalar in
        scalar.value >= 0x20 && scalar.value != 0x7f && scalar.value != 47 && scalar.value != 92
    }.map { String($0) }.joined()
    let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed == "." || trimmed == ".." { return fallback }
    return String(trimmed.prefix(180))
}
