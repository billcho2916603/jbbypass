import Foundation
import Network
import Combine

struct DiscoveredDevice: Identifiable, Equatable {
    let id: String
    let name: String
    let origin: String
    let host: String
    let port: Int
    let instanceId: String
    let lastSeen: Date
}

/// Bonjour discovery of gateways advertising _dsh-mobile._tcp with TXT:
/// deviceName, origin, instanceId, protocol.
/// Discovery only provides metadata; pairing still requires a one-time QR/link secret.
final class LANDiscovery: ObservableObject {
    @Published private(set) var devices: [DiscoveredDevice] = []
    @Published private(set) var statusText: String = "正在查找同一网络中的电脑…"

    private var browser: NWBrowser?

    func start() {
        stop()
        statusText = "正在查找同一网络中的电脑…"

        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_dsh-mobile._tcp", domain: "local."), using: parameters)

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let parsed = LANDiscovery.parse(results: results)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.devices = parsed
                self.statusText = parsed.isEmpty
                    ? "暂未发现电脑。可在电脑上生成配对二维码后扫码，或手动输入地址。"
                    : "发现 \(parsed.count) 台电脑（仍需扫码或配对链接授权）"
            }
        }

        browser.stateUpdateHandler = { [weak self] state in
            let message: String?
            switch state {
            case .failed:
                message = "局域网发现失败。请确认已允许「本地网络」权限，或改用扫码／手动输入。"
            case .waiting(let error):
                message = "局域网发现等待网络：\(error.localizedDescription)"
            case .ready, .cancelled:
                message = nil
            default:
                message = nil
            }
            guard let message else { return }
            Task { @MainActor [weak self] in
                self?.statusText = message
            }
        }

        self.browser = browser
        browser.start(queue: DispatchQueue(label: "com.yg.dshmobile.lan-discovery"))
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    private static func parse(results: Set<NWBrowser.Result>) -> [DiscoveredDevice] {
        var parsed: [DiscoveredDevice] = []
        let now = Date()
        for result in results {
            guard case let .bonjour(txtRecord) = result.metadata else { continue }
            let entries = txtRecord.dictionary
            guard let origin = entries["origin"], origin.hasPrefix("https://"),
                  let instanceId = entries["instanceId"], isValidHex(instanceId, count: 64),
                  let components = URLComponents(string: origin),
                  let host = components.host, !host.isEmpty else { continue }
            let port = components.port ?? 443
            let normalizedOrigin = originString(scheme: "https", host: host.lowercased(), port: port)
            let rawName = entries["deviceName"] ?? "DSH 电脑"
            let name = rawName.isEmpty ? "DSH 电脑" : rawName
            parsed.append(DiscoveredDevice(
                id: instanceId,
                name: name,
                origin: normalizedOrigin,
                host: host.lowercased(),
                port: port,
                instanceId: instanceId,
                lastSeen: now
            ))
        }
        return parsed.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
