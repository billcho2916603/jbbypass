import SwiftUI

@MainActor
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: DeviceStore
    @State private var showClearAllConfirm = false
    @State private var clearedNotice = false

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackgroundView()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        launchCard
                        dataCard
                        aboutCard
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .confirmationDialog("清除全部网页数据？", isPresented: $showClearAllConfirm, titleVisibility: .visible) {
            Button("全部清除", role: .destructive) { clearAll() }
            Button("取消", role: .cancel) { }
        } message: {
            Text("将清除所有电脑在网页视图中的缓存、Cookie 和本地存储。配对令牌会保留，下次打开时会用配对令牌重新登录。")
        }
        .alert("已清除全部网页数据", isPresented: $clearedNotice) {
            Button("好", role: .cancel) { }
        }
    }

    private var launchCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardTitle("启动行为", icon: "sparkles")
            Toggle(isOn: $store.launchDirectly) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("启动时直接进入最近使用的电脑")
                        .font(.system(size: 15, weight: .medium, design: .rounded))
                    Text("关闭后，每次启动都先显示设备列表。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(Color.appAccent)
        }
        .padding(18)
        .appCard()
    }

    private var dataCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardTitle("数据与隐私", icon: "lock.shield")
            Text("配对记录、设备令牌和固定的 CA 证书保存在 iPhone 钥匙串（仅本机、解锁后可访问）。删除 App 或更换设备后需重新配对。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button(role: .destructive) {
                showClearAllConfirm = true
            } label: {
                HStack {
                    Image(systemName: "trash")
                    Text("清除全部网页数据")
                    Spacer()
                }
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.appDanger)
                .padding(13)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.appDanger.opacity(0.09))
                )
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .appCard()
    }

    private var aboutCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            cardTitle("关于", icon: "info.circle")
            infoRow("应用版本", appVersion)
            Divider().overlay(Color.appDivider)
            infoRow("配对协议", "dsh-mobile native-pair / native-renew / native-probe")
            Divider().overlay(Color.appDivider)
            infoRow("网页桥接", "dshMobileNative v1")
            Divider().overlay(Color.appDivider)
            infoRow("兼容性", "需要电脑端启用 dsh-mobile 插件")
            Divider().overlay(Color.appDivider)
            infoRow("网页内核要求", "\(PlatformCompatibility.minimumWebKitDescription)+（DSH 前端脚本）")
            Divider().overlay(Color.appDivider)
            infoRow("当前系统", PlatformCompatibility.diagnosticSummary)
            Text("这是社区风格的第三方 iOS 客户端，直接加载电脑端提供的已认证 HTTPS 页面，不含另一套 DSH 前端。当前版本不含 iroh 实验传输，也不含 Android 式后台常驻通知服务。")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .padding(18)
        .appCard()
    }

    private func cardTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.appAccent)
            Text(title)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .font(.system(size: 13.5, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            Text(value)
                .font(.system(size: 13.5, weight: .medium, design: .rounded))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    private func clearAll() {
        Task { @MainActor in
            await WebCookieBridge.clearAllSiteData()
            clearedNotice = true
        }
    }
}
