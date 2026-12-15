import SwiftUI
import WebKit

private enum CompatibilityProbeState {
    case checking
    case ready
    case unavailable
}

@MainActor
struct WebScreen: View {
    @EnvironmentObject private var store: DeviceStore
    @Environment(\.scenePhase) private var scenePhase
    let deviceID: UUID
    let initialPath: String?
    let onReturnToDevices: () -> Void

    @StateObject private var controller = DSHWebController()
    @State private var showClearConfirm = false
    @State private var allowUnsupportedWebKit = false
    @State private var compatibilityState: CompatibilityProbeState = .checking

    var body: some View {
        Group {
            if let device = store.device(id: deviceID) {
                content(device: device)
            } else {
                missingDevice
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        // The web view stays full height while the software keyboard is visible. The native
        // keyboard bridge reports the covered height to the page after the keyboard settles,
        // so SwiftUI keyboard avoidance must not resize the WKWebView or the bottom toolbar.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                controller.coordinator?.refreshSessionOnForeground()
            }
        }
    }

    private func content(device: PairedDevice) -> some View {
        Group {
            if needsProxyProbe(device: device) && !allowUnsupportedWebKit {
                switch compatibilityState {
                case .checking:
                    compatibilityCheckingView(device: device)
                case .unavailable:
                    compatibilityGate(device: device)
                case .ready:
                    browserContent(device: device)
                }
            } else {
                browserContent(device: device)
            }
        }
        .task(id: compatibilityTaskKey(device: device)) {
            await checkCompatibilityIfNeeded(device: device)
        }
    }

    private func needsProxyProbe(device: PairedDevice) -> Bool {
        !PlatformCompatibility.isWebKitCompatible && device.port == PlatformCompatibility.defaultGatewayPort
    }

    private func compatibilityTaskKey(device: PairedDevice) -> String {
        "\(device.id.uuidString)-\(device.port)-\(device.origin)-\(allowUnsupportedWebKit ? "force" : "auto")"
    }

    private func checkCompatibilityIfNeeded(device: PairedDevice) async {
        guard needsProxyProbe(device: device), !allowUnsupportedWebKit else {
            compatibilityState = .ready
            return
        }
        compatibilityState = .checking
        let proxyPort = await GatewayClient.probeCompatibilityProxy(host: device.host, expectedUpstreamOrigin: device.origin)
        guard !Task.isCancelled else { return }
        guard let proxyPort, store.switchPort(id: deviceID, port: proxyPort) != nil else {
            compatibilityState = .unavailable
            return
        }
        compatibilityState = .ready
    }

    private func compatibilityCheckingView(device: PairedDevice) -> some View {
        ZStack {
            AppBackgroundView()
            VStack(spacing: 14) {
                ProgressView()
                Text("正在检测电脑端兼容代理")
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                Text(device.displayAddress)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text("iOS \(PlatformCompatibility.currentSystemVersion) 的网页内核低于 iOS 16.4，将自动尝试兼容代理端口 \(PlatformCompatibility.compatibilityProxyPort)。")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: 460)
        }
    }

    private func compatibilityGate(device: PairedDevice) -> some View {
        ZStack {
            AppBackgroundView()
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(Color.appWarning.opacity(0.14))
                        .frame(width: 86, height: 86)
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(Color.appWarning)
                }
                Text("需要电脑端兼容代理")
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                Text("当前系统为 iOS \(PlatformCompatibility.currentSystemVersion)，低于 DSH 网页界面要求的 \(PlatformCompatibility.minimumWebKitDescription)。请在电脑上启动 dsh-compat-proxy 兼容代理后重试。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 8) {
                    Label("检测地址：https://\(hostLiteral(device.host)):\(PlatformCompatibility.compatibilityProxyPort)", systemImage: "network")
                    Label("兼容代理会把 DSH 前端脚本转换为旧 WebKit 可解析的语法，配对和令牌保持不变。", systemImage: "arrow.left.arrow.right")
                    Label("如果代理已启动，请确认电脑防火墙放行 TCP \(PlatformCompatibility.compatibilityProxyPort) 入站。", systemImage: "lock.open")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.appWarning.opacity(0.09))
                )

                VStack(spacing: 10) {
                    Button {
                        compatibilityState = .checking
                        Task { await checkCompatibilityIfNeeded(device: device) }
                    } label: {
                        Label("重新检测兼容代理", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryActionButtonStyle())

                    Button {
                        allowUnsupportedWebKit = true
                    } label: {
                        Text("仍然尝试直连")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())

                    Button {
                        onReturnToDevices()
                    } label: {
                        Text("返回设备列表")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }
                .padding(.top, 4)

                Text("设备：\(device.name) · \(device.displayAddress)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .appCard()
            .padding(24)
            .frame(maxWidth: 540)
        }
    }

    private func browserContent(device: PairedDevice) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Color.appBackground
                DSHWebView(
                    device: device,
                    store: store,
                    initialPath: initialPath,
                    controller: controller,
                    onSwitchDevice: { onReturnToDevices() },
                    onDeviceRevoked: {
                        store.markInvalid(id: deviceID, code: "device_revoked")
                        onReturnToDevices()
                    }
                )
                .opacity(controller.errorMessage == nil ? 1 : 0)

                if controller.showLaunchOverlay && controller.errorMessage == nil {
                    launchOverlay(device: device)
                }

                if let message = controller.errorMessage {
                    errorOverlay(device: device, message: message)
                }

                if let toast = controller.toast {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color.black.opacity(0.78)))
                            .padding(.bottom, 18)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            bottomToolbar(device: device)
        }
        .background(Color.appBackground.ignoresSafeArea())
        .confirmationDialog("清除站点数据并重新加载？", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("清除并重新加载", role: .destructive) {
                controller.clearSiteDataAndReload()
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("会清除此电脑在网页视图中的缓存、LocalStorage 和 Cookie，然后使用配对令牌重新建立登录会话。会话记录与草稿以电脑端为准。")
        }
    }

    private func launchOverlay(device: PairedDevice) -> some View {
        ZStack {
            AppBackgroundView()
            VStack(spacing: 14) {
                Image("LaunchLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 96, height: 96)
                Text("正在连接 \(device.name)")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                Text(device.displayAddress)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                ProgressView()
                    .padding(.top, 6)
            }
            .padding(28)
        }
    }

    private func errorOverlay(device: PairedDevice, message: String) -> some View {
        ZStack {
            AppBackgroundView()
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(Color.appDanger.opacity(0.12))
                        .frame(width: 86, height: 86)
                    Image(systemName: device.isInvalid ? "lock.slash" : "wifi.exclamationmark")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(Color.appDanger)
                }
                Text(device.isInvalid ? "配对已失效" : "电脑页面打开失败")
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 10) {
                    Button {
                        controller.retry()
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryActionButtonStyle())

                    Button {
                        onReturnToDevices()
                    } label: {
                        Text(device.isInvalid ? "返回设备列表并重新配对" : "返回设备列表")
                    }
                    .buttonStyle(SecondaryActionButtonStyle())
                }
                .padding(.top, 4)

                if device.isInvalid {
                    Text("请在电脑端重新生成配对二维码，然后在「添加电脑」中扫描或粘贴新的配对链接。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(24)
            .appCard()
            .padding(24)
            .frame(maxWidth: 520)
        }
    }

    private func bottomToolbar(device: PairedDevice) -> some View {
        HStack(spacing: 0) {
            toolbarButton("chevron.left", "设备") {
                onReturnToDevices()
            }
            toolbarButton("chevron.backward", "后退", enabled: controller.canGoBack) {
                controller.goBack()
            }
            toolbarButton("arrow.clockwise", "刷新", enabled: controller.errorMessage == nil) {
                controller.reloadCurrent()
            }

            Menu {
                Button {
                    controller.renewSession()
                } label: {
                    Label("刷新登录会话", systemImage: "arrow.triangle.2.circlepath")
                }
                Divider()
                Button {
                    controller.coordinator?.changeDisplayScale(by: -5)
                } label: {
                    Label("缩小页面", systemImage: "minus.magnifyingglass")
                }
                Button {
                    controller.coordinator?.changeDisplayScale(by: 5)
                } label: {
                    Label("放大页面", systemImage: "plus.magnifyingglass")
                }
                Button {
                    controller.coordinator?.resetDisplayScale()
                } label: {
                    Label("页面缩放恢复 100%", systemImage: "1.magnifyingglass")
                }
                Divider()
                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Label("清除站点数据并重新加载", systemImage: "trash")
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 20, weight: .medium))
                    Text("更多")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(Color.appAccent)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .contentShape(Rectangle())
            }
        }
        .padding(.top, 7)
        .padding(.bottom, 4)
        .background {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea(edges: .bottom)
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.appDivider)
                .frame(height: 0.5)
        }
    }

    private func toolbarButton(_ icon: String, _ title: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(enabled ? Color.appAccent : Color.secondary.opacity(0.45))
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
    }

    private var missingDevice: some View {
        ZStack {
            AppBackgroundView()
            VStack(spacing: 16) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
                Text("这台电脑的配对记录已被删除")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Button("返回设备列表") { onReturnToDevices() }
                    .buttonStyle(PrimaryActionButtonStyle())
            }
            .padding(24)
            .appCard()
            .padding(24)
        }
    }
}
