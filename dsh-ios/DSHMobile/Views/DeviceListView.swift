import SwiftUI
import WebKit

@MainActor
struct DeviceListView: View {
    private enum ActiveSheet: String, Identifiable {
        case add
        case settings
        var id: String { rawValue }
    }

    @EnvironmentObject private var store: DeviceStore
    let openDevice: (UUID, String?) -> Void

    @State private var activeSheet: ActiveSheet?
    @State private var probingIDs: Set<UUID> = []
    @State private var notice: Notice?
    @State private var renameTarget: PairedDevice?
    @State private var renameText: String = ""
    @State private var showRenameAlert = false
    @State private var deleteTarget: PairedDevice?
    @State private var showDeleteConfirm = false

    var body: some View {
        ZStack {
            AppBackgroundView()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if store.devices.isEmpty {
                        emptyState
                    } else {
                        deviceList
                    }
                    footerHint
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 36)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .alert(renameTitle, isPresented: $showRenameAlert) {
                TextField("电脑名称", text: $renameText)
                Button("取消", role: .cancel) { renameTarget = nil }
                Button("保存") { commitRename() }
            } message: {
                Text("名称只保存在这台设备上。")
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .add:
                AddDeviceView { device in
                    activeSheet = nil
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        openDevice(device.id, nil)
                    }
                }
                .environmentObject(store)
            case .settings:
                SettingsView()
                    .environmentObject(store)
            }
        }
        .alert(item: $notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("好")))
        }
        .confirmationDialog(deleteTitle, isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除设备", role: .destructive) { commitDelete() }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("将删除本机保存的配对凭据和登录状态，不会撤销电脑端的授权。")
        }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("我的电脑")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                Text("DeepSeek Harness · 移动访问")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            CircleIconButton(systemName: "gearshape") {
                activeSheet = .settings
            }
            .accessibilityLabel("设置")
            Button {
                activeSheet = .add
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(AppTheme.brandGradient))
                    .shadow(color: Color.appAccent.opacity(0.30), radius: 10, x: 0, y: 5)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("添加电脑")
        }
        .padding(.top, 4)
    }

    private var deviceList: some View {
        LazyVStack(spacing: 14) {
            ForEach(store.sortedDevices) { device in
                DeviceCardView(
                    device: device,
                    isProbing: probingIDs.contains(device.id),
                    onOpen: { openDevice(device.id, nil) },
                    onProbe: { probe(device) },
                    onRename: {
                        renameTarget = device
                        renameText = device.name
                        showRenameAlert = true
                    },
                    onClearSiteData: { clearSiteData(device) },
                    onDelete: {
                        deleteTarget = device
                        showDeleteConfirm = true
                    }
                )
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(Color.appAccent.opacity(0.11))
                    .frame(width: 96, height: 96)
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 38, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
            }
            VStack(spacing: 8) {
                Text("还没有配对的电脑")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                Text("在电脑端打开 DeepSeek Harness → 移动访问 → 局域网访问，生成配对二维码后在这里扫描，或粘贴配对链接。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                activeSheet = .add
            } label: {
                Label("添加电脑", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(PrimaryActionButtonStyle())

            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                Text("配对令牌保存在 iPhone 钥匙串，只用于已配对的电脑。")
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
            .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .appCard()
    }

    @ViewBuilder
    private var footerHint: some View {
        if !store.devices.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .padding(.top, 1)
                Text("点按卡片进入电脑；点右上角「添加电脑」可继续配对。删除本机记录不会撤销电脑端授权，请在电脑端「移动访问」中管理已配对设备。")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 4)
        }
    }

    private var renameTitle: String {
        "重命名“\(renameTarget?.name ?? "电脑")”"
    }

    private var deleteTitle: String {
        "删除“\(deleteTarget?.name ?? "电脑")”？"
    }

    // MARK: - Actions

    private func probe(_ device: PairedDevice) {
        guard !probingIDs.contains(device.id) else { return }
        probingIDs.insert(device.id)
        Task { @MainActor in
            defer { probingIDs.remove(device.id) }
            do {
                let response = try await GatewayClient.nativeProbe(device: device)
                guard let updated = store.applyProbe(id: device.id, response) else {
                    throw GatewayError(code: "identity_mismatch")
                }
                notice = Notice(
                    title: "连接正常",
                    message: "\(updated.name) 可以访问，授权有效期至 \(friendlyDateTime(updated.deviceExpiresAt))。"
                )
            } catch {
                let gateway = error as? GatewayError ?? GatewayError(code: "failed")
                if gateway.invalidatesDevice {
                    store.markInvalid(id: device.id, code: gateway.code)
                }
                notice = Notice(title: "检测失败", message: gateway.errorDescription ?? "请稍后重试。")
            }
        }
    }

    private func clearSiteData(_ device: PairedDevice) {
        Task { @MainActor in
            await WebCookieBridge.clearSiteData(host: device.host)
            notice = Notice(title: "已清除站点数据", message: "下次连接“\(device.name)”时会重新建立登录会话。")
        }
    }

    private func commitRename() {
        guard let target = renameTarget else { return }
        let candidate = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renameTarget = nil
        guard normalizedDeviceName(candidate) != nil else {
            notice = Notice(title: "名称无效", message: "请输入 1–64 个字符的名称。")
            return
        }
        _ = store.rename(id: target.id, name: candidate)
    }

    private func commitDelete() {
        guard let target = deleteTarget else { return }
        deleteTarget = nil
        Task { @MainActor in
            let stillUsedByAnotherDevice = store.devices.contains { other in
                other.id != target.id && other.host.lowercased() == target.host.lowercased()
            }
            if !stillUsedByAnotherDevice {
                await WebCookieBridge.clearAuthCookies(host: target.host, store: WKWebsiteDataStore.default().httpCookieStore)
            }
            store.remove(id: target.id)
        }
    }
}
