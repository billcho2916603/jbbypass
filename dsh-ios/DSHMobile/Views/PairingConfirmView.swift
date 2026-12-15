import SwiftUI

@MainActor
struct PairingConfirmView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: DeviceStore
    let link: PairingLink
    let onPaired: (PairedDevice) -> Void

    @State private var name: String
    @State private var isPairing = false
    @State private var errorMessage: String?
    @State private var didSucceed = false

    init(link: PairingLink, defaultName: String, onPaired: @escaping (PairedDevice) -> Void) {
        self.link = link
        self.onPaired = onPaired
        _name = State(initialValue: defaultName)
    }

    var body: some View {
        ZStack {
            AppBackgroundView()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    hero
                    nameCard
                    detailsCard
                    securityNote
                    if let errorMessage {
                        InlineMessageView(text: errorMessage)
                    }
                    Button {
                        startPairing()
                    } label: {
                        HStack(spacing: 8) {
                            if isPairing {
                                ProgressView()
                                    .tint(.white)
                            }
                            Text(isPairing ? "正在校验并配对…" : didSucceed ? "配对成功" : "配对并连接")
                        }
                    }
                    .buttonStyle(PrimaryActionButtonStyle(isEnabled: !isPairing && !didSucceed && normalizedDeviceName(name) != nil))
                    .disabled(isPairing || didSucceed || normalizedDeviceName(name) == nil)

                    if isPairing {
                        Text("正在获取电脑证书、核对指纹并交换设备令牌。一次性配对码使用后即失效。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("确认配对")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("取消") { dismiss() }
                    .disabled(isPairing)
            }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .interactiveDismissDisabled(isPairing)
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(AppTheme.brandGradient)
                Image(systemName: link.requiresPinnedCA ? "lock.shield" : "desktopcomputer")
                    .font(.system(size: 25, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: 4) {
                Text("连接到这台电脑")
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                Text(link.origin)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .appCard()
    }

    private var nameCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("这台 iPhone 在电脑上的名称")
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
            TextField("设备名称", text: $name)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .font(.system(size: 16, weight: .medium, design: .rounded))
                .padding(13)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.appFieldBackground)
                )
                .disabled(isPairing)
            Text("最多 64 个字符，电脑端的已配对设备列表会显示这个名称。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(18)
        .appCard()
    }

    private var detailsCard: some View {
        VStack(spacing: 0) {
            detailRow("电脑地址", link.origin, monospaced: true)
            Divider().overlay(Color.appDivider)
            detailRow("通道校验", link.methodLabel)
            Divider().overlay(Color.appDivider)
            detailRow("身份指纹", link.expectedInstanceId.map { String($0.prefix(16)) + "…" } ?? "配对时由电脑确认")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 4)
        .appCard()
    }

    private func detailRow(_ title: String, _ value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(monospaced ? .system(size: 12.5, design: .monospaced) : .system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 13)
    }

    private var securityNote: some View {
        InlineMessageView(
            text: link.requiresPinnedCA
                ? "这是一条需要私有 CA 的配对密钥。App 会先核对电脑证书的 SHA-256 指纹并固定该 CA，之后的连接只信任这张证书。配对令牌只保存在 iPhone 钥匙串。"
                : "App 会优先获取并核对电脑的私有 CA 证书；若电脑使用受系统信任的 HTTPS 证书，则按系统信任校验。配对令牌只保存在 iPhone 钥匙串。",
            color: .appAccent,
            systemImage: "lock.shield.fill"
        )
    }

    private func startPairing() {
        guard !isPairing, !didSucceed else { return }
        guard let cleanName = normalizedDeviceName(name) else {
            errorMessage = "请输入 1–64 个字符的设备名称。"
            return
        }
        isPairing = true
        errorMessage = nil
        Task { @MainActor in
            do {
                let device = try await PairingService.pair(link: link, label: cleanName)
                let saved = store.upsert(device)
                didSucceed = true
                isPairing = false
                onPaired(saved)
            } catch {
                let gateway = error as? GatewayError ?? GatewayError(code: "failed")
                errorMessage = gateway.errorDescription ?? "配对失败，请重试。"
                isPairing = false
            }
        }
    }
}
