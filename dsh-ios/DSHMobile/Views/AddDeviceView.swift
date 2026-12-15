import SwiftUI
import UIKit

@MainActor
struct AddDeviceView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: DeviceStore
    @StateObject private var discovery = LANDiscovery()
    let onPaired: (PairedDevice) -> Void

    @State private var linkText = ""
    @State private var serverAddress = ""
    @State private var manualKey = ""
    @State private var linkError: String?
    @State private var manualError: String?
    @State private var showScanner = false
    @State private var pendingLink: PairingLink?
    @State private var copiedInstanceId: String?

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackgroundView()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        scanCard
                        pasteCard
                        manualCard
                        discoveredCard
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("添加电脑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .sheet(item: $pendingLink) { link in
            NavigationStack {
                PairingConfirmView(link: link, defaultName: defaultDeviceName()) { device in
                    pendingLink = nil
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        onPaired(device)
                    }
                }
                .environmentObject(store)
            }
        }
        .fullScreenCover(isPresented: $showScanner) {
            QRScannerView(
                onCode: { code in
                    showScanner = false
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        parseAndContinue(code)
                    }
                },
                onCancel: { showScanner = false }
            )
            .ignoresSafeArea()
        }
        .onAppear { discovery.start() }
        .onDisappear { discovery.stop() }
    }

    // MARK: - Sections

    private var scanCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(AppTheme.brandGradient)
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 4) {
                    Text("扫描配对二维码")
                        .font(.system(size: 19, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                    Text("在电脑端「移动访问」中选择局域网或远程通道，点「生成配对二维码」后扫描。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                showScanner = true
            } label: {
                Label("打开相机扫码", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(PrimaryActionButtonStyle())
        }
        .padding(18)
        .appCard()
    }

    private var pasteCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("粘贴配对链接", icon: "link")
            Text("使用电脑端「复制配对链接」得到的链接，支持局域网和自建私有 CA 的远程通道。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .bottom, spacing: 8) {
                TextField("https://192.168.1.10:3443/mobile-access/pair#…", text: $linkText, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .keyboardType(.URL)
                    .font(.system(size: 13, design: .monospaced))
                    .lineLimit(2...4)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(Color.appFieldBackground)
                    )
                Button("粘贴") {
                    if let value = UIPasteboard.general.string {
                        linkText = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        linkError = nil
                    }
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.appAccent)
                .frame(height: 44)
                .padding(.horizontal, 12)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.appAccent.opacity(0.11))
                )
            }

            if let linkError {
                InlineMessageView(text: linkError)
            }

            Button {
                parseAndContinue(linkText)
            } label: {
                Text("解析链接")
            }
            .buttonStyle(PrimaryActionButtonStyle(isEnabled: !linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            .disabled(linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(18)
        .appCard()
    }

    private var manualCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("手动输入地址和密钥", icon: "key")
            Text("填写电脑的 HTTPS 地址，以及 dsh1.… / dsh2.… App 密钥。仅有 43 位配对码时，地址须使用受系统信任的 HTTPS 证书。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            fieldLabel("电脑地址")
            TextField("https://192.168.1.10:3443", text: $serverAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .keyboardType(.URL)
                .font(.system(size: 14, design: .monospaced))
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.appFieldBackground)
                )

            fieldLabel("配对密钥")
            TextField("dsh1.… 或 dsh2.…", text: $manualKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .font(.system(size: 13, design: .monospaced))
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.appFieldBackground)
                )

            if let manualError {
                InlineMessageView(text: manualError)
            }

            Button {
                parseManual()
            } label: {
                Text("解析并继续")
            }
            .buttonStyle(PrimaryActionButtonStyle(isEnabled: canParseManual))
            .disabled(!canParseManual)
        }
        .padding(18)
        .appCard()
    }

    private var discoveredCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("同一网络中的电脑", icon: "dot.radiowaves.left.and.right")
            Text(discovery.statusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(discovery.devices) { item in
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(AppTheme.tealGradient)
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 36, height: 36)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                        Text(item.origin)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Button(copiedInstanceId == item.id ? "已复制" : "复制地址") {
                        UIPasteboard.general.string = item.origin
                        copiedInstanceId = item.id
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            if copiedInstanceId == item.id { copiedInstanceId = nil }
                        }
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.appFieldBackground)
                )
            }

            Text("发现只提供地址，不代表已经授权。仍需在电脑上生成配对二维码或配对链接。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .appCard()
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.appAccent)
            Text(title)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
        }
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
    }

    private var canParseManual: Bool {
        !manualKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func defaultDeviceName() -> String {
        let raw = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalizedDeviceName(raw) ?? "iPhone"
    }

    // MARK: - Parsing

    private func parseAndContinue(_ raw: String) {
        linkError = nil
        do {
            pendingLink = try PairingLinkParser.parse(raw)
        } catch {
            linkError = (error as? LocalizedError)?.errorDescription ?? "配对链接解析失败。"
        }
    }

    private func parseManual() {
        manualError = nil
        do {
            pendingLink = try PairingLinkParser.parse(manualKey, serverAddress: serverAddress)
        } catch {
            manualError = (error as? LocalizedError)?.errorDescription ?? "配对信息解析失败。"
        }
    }
}
