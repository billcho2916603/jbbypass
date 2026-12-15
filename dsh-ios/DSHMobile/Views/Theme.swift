import SwiftUI
import UIKit

extension Color {
    static let appAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.38, green: 0.63, blue: 1.0, alpha: 1)
            : UIColor(red: 0.11, green: 0.35, blue: 0.92, alpha: 1)
    })

    static let appBackground = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.035, green: 0.055, blue: 0.10, alpha: 1)
            : UIColor(red: 0.945, green: 0.965, blue: 1.0, alpha: 1)
    })

    static let appCard = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.085, green: 0.115, blue: 0.18, alpha: 0.94)
            : UIColor(white: 1.0, alpha: 0.86)
    })

    static let appCardBorder = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.09)
            : UIColor(red: 0.12, green: 0.25, blue: 0.50, alpha: 0.10)
    })

    static let appFieldBackground = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.06)
            : UIColor(red: 0.10, green: 0.20, blue: 0.42, alpha: 0.055)
    })

    static let appDivider = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.08)
            : UIColor(red: 0.10, green: 0.18, blue: 0.35, alpha: 0.08)
    })

    static let appSuccess = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.30, green: 0.85, blue: 0.60, alpha: 1)
            : UIColor(red: 0.05, green: 0.60, blue: 0.38, alpha: 1)
    })

    static let appWarning = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1.0, green: 0.72, blue: 0.30, alpha: 1)
            : UIColor(red: 0.85, green: 0.48, blue: 0.04, alpha: 1)
    })

    static let appDanger = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1.0, green: 0.42, blue: 0.42, alpha: 1)
            : UIColor(red: 0.82, green: 0.16, blue: 0.20, alpha: 1)
    })
}

enum AppTheme {
    static let brandGradient = LinearGradient(
        colors: [Color(red: 0.08, green: 0.29, blue: 0.92), Color(red: 0.18, green: 0.58, blue: 0.98)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let tealGradient = LinearGradient(
        colors: [Color(red: 0.06, green: 0.60, blue: 0.64), Color(red: 0.08, green: 0.44, blue: 0.86)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

struct AppBackgroundView: View {
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.appBackground
                Circle()
                    .fill(Color.appAccent.opacity(0.20))
                    .frame(width: max(proxy.size.width, 320) * 0.95)
                    .blur(radius: 95)
                    .offset(x: proxy.size.width * 0.38, y: -proxy.size.height * 0.30)
                Circle()
                    .fill(Color(red: 0.16, green: 0.78, blue: 0.92).opacity(0.13))
                    .frame(width: max(proxy.size.width, 320) * 0.85)
                    .blur(radius: 100)
                    .offset(x: -proxy.size.width * 0.42, y: proxy.size.height * 0.32)
            }
        }
        .ignoresSafeArea()
    }
}

struct AppCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 24

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.appCard)
                    .shadow(color: Color.black.opacity(0.07), radius: 18, x: 0, y: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.appCardBorder, lineWidth: 1)
            )
    }
}

extension View {
    func appCard(cornerRadius: CGFloat = 24) -> some View {
        modifier(AppCardModifier(cornerRadius: cornerRadius))
    }
}

struct BadgeView: View {
    let text: String
    var color: Color = .appAccent
    var filled: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .foregroundStyle(filled ? Color.white : color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(filled ? color : color.opacity(0.13)))
    }
}

struct CircleIconButton: View {
    let systemName: String
    var tint: Color = .primary
    var background: Color = .appCard
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 42, height: 42)
                .background(Circle().fill(background))
                .overlay(Circle().strokeBorder(Color.appCardBorder, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

struct PrimaryActionButtonStyle: ButtonStyle {
    var color: Color = .appAccent
    var isEnabled: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(color.opacity(!isEnabled ? 0.42 : (configuration.isPressed ? 0.82 : 1)))
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct SecondaryActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold, design: .rounded))
            .foregroundStyle(Color.appAccent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(configuration.isPressed ? Color.appAccent.opacity(0.14) : Color.appCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.appCardBorder, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct InlineMessageView: View {
    let text: String
    var color: Color = .appDanger
    var systemImage: String = "exclamationmark.triangle.fill"

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .padding(.top, 2)
            Text(text)
                .font(.footnote)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(color.opacity(0.10))
        )
    }
}

struct Notice: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}
