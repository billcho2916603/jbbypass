import Foundation

/// Coalesces native session renewals per device. Cookies are installed by the caller after this returns,
/// because the web client only treats a renewal as complete once the new cookies are in WebKit.
@MainActor
final class SessionRenewer {
    static let shared = SessionRenewer()
    private var inFlight: [UUID: Task<PairedDevice, Error>] = [:]

    private init() {}

    func renew(device: PairedDevice, store: DeviceStore) async throws -> PairedDevice {
        if let existing = inFlight[device.id] {
            return try await existing.value
        }

        let task = Task<PairedDevice, Error> {
            do {
                let response = try await GatewayClient.nativeRenew(device: device)
                guard let updated = store.applyRenewal(id: device.id, response) else {
                    throw GatewayError(code: "identity_mismatch")
                }
                return updated
            } catch {
                if let gateway = error as? GatewayError, gateway.invalidatesDevice {
                    store.markInvalid(id: device.id, code: gateway.code)
                }
                throw error
            }
        }
        inFlight[device.id] = task
        defer { inFlight[device.id] = nil }
        return try await task.value
    }
}
