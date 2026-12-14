import Foundation
import Combine

/// Owns the paired-computer records. All credentials are persisted together in one Keychain item.
/// Mutations are performed on the main thread by the SwiftUI layer and by @MainActor coordinators.
final class DeviceStore: ObservableObject {
    @Published private(set) var devices: [PairedDevice] = []
    @Published var launchDirectly: Bool {
        didSet { defaults.set(launchDirectly, forKey: Keys.launchDirectly) }
    }
    @Published private(set) var lastDeviceID: UUID?

    private let defaults: UserDefaults
    private let keychain = KeychainStore(service: "com.yg.dshmobile", account: "paired-devices-v1")

    private enum Keys {
        static let launchDirectly = "dsh.launchDirectly"
        static let lastDeviceID = "dsh.lastDeviceID"
        static let installMarker = "dsh.installMarker"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.launchDirectly = (defaults.object(forKey: Keys.launchDirectly) as? Bool) ?? true

        // Keychain entries can outlive an app deletion. Start clean on a fresh installation.
        if defaults.string(forKey: Keys.installMarker) == nil {
            _ = keychain.delete()
            defaults.set(UUID().uuidString, forKey: Keys.installMarker)
        }

        load()
        if let raw = defaults.string(forKey: Keys.lastDeviceID),
           let id = UUID(uuidString: raw),
           devices.contains(where: { $0.id == id }) {
            lastDeviceID = id
        }
    }

    var sortedDevices: [PairedDevice] {
        devices.sorted { $0.lastUsedAt > $1.lastUsedAt }
    }

    var mostRecentUsableDevice: PairedDevice? {
        sortedDevices.first(where: { !$0.isInvalid })
    }

    func device(id: UUID) -> PairedDevice? {
        devices.first(where: { $0.id == id })
    }

    /// Insert or replace a pairing. Re-pairing the same origin and instance keeps the local id,
    /// custom name and page scale so the existing card simply starts working again.
    @discardableResult
    func upsert(_ device: PairedDevice) -> PairedDevice {
        var stored = device
        if let index = devices.firstIndex(where: { $0.origin == device.origin && $0.instanceId == device.instanceId }) {
            let existing = devices[index]
            stored.id = existing.id
            stored.createdAt = existing.createdAt
            stored.name = existing.name
            stored.displayScalePercent = existing.displayScalePercent
            devices[index] = stored
        } else {
            // The same address now belongs to a different gateway instance (for example after a reinstall);
            // its old pairing can no longer authenticate, so replace it instead of leaving a dead duplicate.
            devices.removeAll(where: { $0.origin == device.origin })
            devices.append(stored)
        }
        lastDeviceID = stored.id
        defaults.set(stored.id.uuidString, forKey: Keys.lastDeviceID)
        persist()
        return stored
    }

    func applyRenewal(id: UUID, _ response: NativeRenewResponse) -> PairedDevice? {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return nil }
        guard let updated = devices[index].applyingRenewal(response) else { return nil }
        devices[index] = updated
        persist()
        return updated
    }

    func applyProbe(id: UUID, _ response: NativeProbeResponse) -> PairedDevice? {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return nil }
        guard let updated = devices[index].applyingProbe(response) else { return nil }
        devices[index] = updated
        persist()
        return updated
    }

    func markUsed(id: UUID) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[index].lastUsedAt = Date()
        lastDeviceID = id
        defaults.set(id.uuidString, forKey: Keys.lastDeviceID)
        persist()
    }

    /// Move a paired computer to the compatibility proxy port, keeping all tokens and the pinned CA.
    /// The gateway identity is unchanged; the proxy rewrites Origin toward the real gateway.
    @discardableResult
    func switchPort(id: UUID, port: Int) -> PairedDevice? {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return nil }
        let current = devices[index]
        guard port > 0, port <= 65_535 else { return current }
        if current.port != port {
            devices[index].port = port
            devices[index].origin = originString(scheme: "https", host: current.host, port: port)
            persist()
        }
        return devices[index]
    }

    @discardableResult
    func rename(id: UUID, name: String) -> Bool {
        guard let clean = normalizedDeviceName(name), let index = devices.firstIndex(where: { $0.id == id }) else { return false }
        devices[index].name = clean
        persist()
        return true
    }

    @discardableResult
    func setDisplayScale(id: UUID, percent: Int) -> Int {
        let clamped = min(125, max(80, percent))
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return clamped }
        if devices[index].displayScalePercent != clamped {
            devices[index].displayScalePercent = clamped
            persist()
        }
        return clamped
    }

    func markInvalid(id: UUID, code: String) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        if devices[index].invalidReason != code {
            devices[index].invalidReason = code
            persist()
        }
    }

    func remove(id: UUID) {
        devices.removeAll(where: { $0.id == id })
        if lastDeviceID == id {
            lastDeviceID = sortedDevices.first(where: { !$0.isInvalid })?.id
            if let lastDeviceID {
                defaults.set(lastDeviceID.uuidString, forKey: Keys.lastDeviceID)
            } else {
                defaults.removeObject(forKey: Keys.lastDeviceID)
            }
        }
        persist()
    }

    func removeAll() {
        devices = []
        lastDeviceID = nil
        defaults.removeObject(forKey: Keys.lastDeviceID)
        persist()
    }

    private func load() {
        guard let data = keychain.read() else {
            devices = []
            return
        }
        do {
            devices = try JSONDecoder().decode([PairedDevice].self, from: data)
        } catch {
            devices = []
        }
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(devices)
            _ = keychain.write(data)
        } catch {
            // Encoding a value-type record cannot normally fail. Keep the in-memory state usable.
        }
    }
}
