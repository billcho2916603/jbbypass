import SwiftUI

@MainActor
struct DeviceCardView: View {
    let device: PairedDevice
    let isProbing: Bool
    let onOpen: () -> Void
    let onProbe: () -> Void
    let onRename: () -> Void
    let onClearSiteData: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Button(action: onOpen) {
                HStack(alignment: .center, spacing: 14) {
                    iconTile
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(device.name)
                                .font(.system(size: 17, weight: .semibold, design: .rounded))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if device.isInvalid {
                                BadgeView(text: "需重新配对", color: .appWarning)
                            }
                        }
                        Text(device.displayAddress)
                            .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            BadgeView(text: device.connectionKind.label, color: device.connectionKind == .remote ? .appAccent : .appSuccess)
                            if device.usesPinnedCA {
                                BadgeView(text: "已固定 CA", color: .appAccent)
                            }
                            Text("最近使用 \(friendlyRelativeTime(device.lastUsedAt))")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isProbing {
                ProgressView()
                    .frame(width: 36, height: 44)
            } else {
                Menu {
                    Button { onProbe() } label: { Label("检测连接", systemImage: "dot.radiowaves.left.and.right") }
                    Button { onRename() } label: { Label("重命名", systemImage: "pencil") }
                    Button { onClearSiteData() } label: { Label("清除站点数据", systemImage: "trash") }
                    Divider()
                    Button(role: .destructive) { onDelete() } label: { Label("删除设备", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 14)
        .appCard(cornerRadius: 22)
    }

    private var iconTile: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(device.connectionKind == .remote ? AppTheme.brandGradient : AppTheme.tealGradient)
            Image(systemName: device.connectionKind == .remote ? "globe" : "desktopcomputer")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 52, height: 52)
        .overlay(alignment: .bottomTrailing) {
            Circle()
                .fill(device.isInvalid ? Color.appWarning : Color.appSuccess)
                .frame(width: 12, height: 12)
                .overlay(Circle().stroke(Color.appCard, lineWidth: 2))
                .offset(x: 3, y: 3)
        }
    }
}
