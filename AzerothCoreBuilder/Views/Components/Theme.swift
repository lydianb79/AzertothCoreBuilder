import SwiftUI

enum Theme {
    static func qualityColor(_ q: Int64) -> Color {
        switch q {
        case 0: return Color(red: 0.62, green: 0.62, blue: 0.62)
        case 1: return .primary
        case 2: return Color(red: 0.12, green: 0.75, blue: 0.0)
        case 3: return Color(red: 0.0, green: 0.44, blue: 0.87)
        case 4: return Color(red: 0.64, green: 0.21, blue: 0.93)
        case 5: return Color(red: 1.0, green: 0.5, blue: 0.0)
        case 6: return Color(red: 0.9, green: 0.8, blue: 0.5)
        case 7: return Color(red: 0.0, green: 0.8, blue: 1.0)
        default: return .primary
        }
    }

    /// Quality colors as they appear on the dark in-game tooltip.
    static func tooltipQualityColor(_ q: Int64) -> Color {
        q == 1 ? .white : qualityColor(q)
    }

    static let tooltipBackground = LinearGradient(colors: [Color(red: 0.04, green: 0.05, blue: 0.12), Color(red: 0.02, green: 0.02, blue: 0.06)],
                                                  startPoint: .top, endPoint: .bottom)
    static let tooltipGreen = Color(red: 0.12, green: 1.0, blue: 0.0)
    static let tooltipGold = Color(red: 1.0, green: 0.82, blue: 0.0)
}

/// A rounded, colored SF Symbol tile like in System Settings.
struct IconTile: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 22

    var body: some View {
        let icon = Wow.iconForSymbol[symbol].flatMap { WowAssets.shared.icons?.icon($0) }
        WowIconSlot(image: icon, symbol: symbol, tint: color, size: size)
    }
}

struct Badge: View {
    let text: String
    var color: Color = .secondary
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.16)))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(color.opacity(0.45), lineWidth: 0.5))
    }
}

struct CardBackground: ViewModifier {
    var padding: CGFloat = 14
    func body(content: Content) -> some View {
        content.modifier(WowFrame(padding: padding))
    }
}

extension View {
    func card(padding: CGFloat = 14) -> some View { modifier(CardBackground(padding: padding)) }
}

struct ToastView: View {
    let toast: Toast
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).font(.title3)
            Text(toast.message).font(.callout).lineLimit(3)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Capsule().fill(LinearGradient(colors: [Wow.panelTop, Wow.panelBottom], startPoint: .top, endPoint: .bottom)))
        .overlay(Capsule().strokeBorder(Wow.goldDim, lineWidth: 1))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .frame(maxWidth: 560)
    }
    private var icon: String {
        switch toast.style {
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }
    private var color: Color {
        switch toast.style {
        case .success: return .green
        case .info: return .blue
        case .error: return .red
        }
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message)
        }
    }
}

/// Copper → "1g 23s 45c" style.
enum Money {
    static func parts(_ copper: Int64) -> (g: Int64, s: Int64, c: Int64) {
        let v = max(0, copper)
        return (v / 10000, (v / 100) % 100, v % 100)
    }
    static func format(_ copper: Int64) -> String {
        let p = parts(copper)
        var out: [String] = []
        if p.g > 0 { out.append("\(p.g)g") }
        if p.s > 0 { out.append("\(p.s)s") }
        if p.c > 0 || out.isEmpty { out.append("\(p.c)c") }
        return out.joined(separator: " ")
    }
}

struct MoneyText: View {
    let copper: Int64
    var body: some View {
        let p = Money.parts(copper)
        HStack(spacing: 4) {
            if p.g > 0 { coin(p.g, Color(red: 1, green: 0.82, blue: 0)) }
            if p.s > 0 || p.g > 0 { coin(p.s, Color(white: 0.78)) }
            coin(p.c, Color(red: 0.8, green: 0.5, blue: 0.25))
        }
    }
    private func coin(_ v: Int64, _ c: Color) -> some View {
        HStack(spacing: 2) {
            Text("\(v)").monospacedDigit()
            Circle().fill(c.gradient).frame(width: 8, height: 8)
        }
    }
}
