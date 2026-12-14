import SwiftUI

struct AppRoute: Hashable {
    let id: UUID
    let deviceID: UUID
    let path: String?

    init(id: UUID = UUID(), deviceID: UUID, path: String? = nil) {
        self.id = id
        self.deviceID = deviceID
        self.path = path
    }
}

@MainActor
struct RootView: View {
    @EnvironmentObject private var store: DeviceStore
    @EnvironmentObject private var router: NotificationRouter
    @State private var path: [AppRoute] = []
    @State private var didHandleLaunch = false

    var body: some View {
        NavigationStack(path: $path) {
            DeviceListView(openDevice: { deviceID, routePath in
                path.append(AppRoute(deviceID: deviceID, path: routePath))
            })
            .navigationDestination(for: AppRoute.self) { route in
                if let device = store.device(id: route.deviceID) {
                    WebScreen(
                        deviceID: device.id,
                        initialPath: route.path,
                        onReturnToDevices: { path.removeAll() }
                    )
                    .id(route.id)
                } else {
                    MissingDeviceView(onBack: { path.removeAll() })
                }
            }
        }
        .onAppear { handleLaunch() }
        .onChange(of: router.pending) { pending in
            handlePendingRoute(pending)
        }
    }

    private func handleLaunch() {
        guard !didHandleLaunch else { return }
        didHandleLaunch = true
        if let pending = router.pending {
            handlePendingRoute(pending)
            return
        }
        guard store.launchDirectly, path.isEmpty, let device = store.mostRecentUsableDevice else { return }
        path = [AppRoute(deviceID: device.id, path: nil)]
    }

    private func handlePendingRoute(_ pending: PendingNotificationRoute?) {
        guard let pending else { return }
        router.consume()
        guard store.device(id: pending.deviceID) != nil else { return }
        path = [AppRoute(deviceID: pending.deviceID, path: pending.path)]
    }
}

private struct MissingDeviceView: View {
    let onBack: () -> Void

    var body: some View {
        ZStack {
            AppBackgroundView()
            VStack(spacing: 16) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
                Text("这台电脑的配对记录已被删除")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Button("返回设备列表", action: onBack)
                    .buttonStyle(PrimaryActionButtonStyle())
            }
            .padding(28)
            .appCard()
            .padding(24)
        }
        .navigationBarBackButtonHidden(true)
    }
}
