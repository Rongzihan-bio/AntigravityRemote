import SwiftUI

/// Antigravity's visual contract. Dynamic colors resolve using the system appearance.
/// All sizing is in points; text uses Dynamic Type styles rather than fixed sizes.
enum AGTheme {
    private static func uiColor(_ light: UInt32, _ dark: UInt32) -> UIColor {
        UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }
    private static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: uiColor(light, dark))
    }
    // UIKit text renderers use the original dynamic colors, not a Color → UIColor
    // round trip which can capture the ambient appearance when attributes are built.
    static let nativeText = uiColor(0x17191E, 0xF2F3F5)
    static let nativeInset = uiColor(0xEEEFF2, 0x202329)
    static let nativeLink = uiColor(0x285AC5, 0x91B5FF)
    static let canvas = color(0xF7F7F8, 0x0D0E11)
    static let surface = color(0xFFFFFF, 0x16181D)
    static let inset = Color(uiColor: nativeInset)
    static let text = Color(uiColor: nativeText)
    static let secondary = color(0x626772, 0xA3A9B5)
    static let action = color(0x111111, 0xF5F5F5)
    static let onAction = color(0xFFFFFF, 0x111111)
    static let success = color(0x19734E, 0x73CBA7)
    static let warning = color(0x8A5208, 0xE7B363)
    static let danger = color(0xB7413D, 0xF18C84)
    static let link = Color(uiColor: nativeLink)
    static let accent = color(0x4F46E5, 0x98A2FF)
    static let border = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.08) : UIColor.black.withAlphaComponent(0.06)
    })
    static let terminal = Color(red: 13/255, green: 14/255, blue: 17/255)
    static let terminalText = Color(red: 229/255, green: 233/255, blue: 240/255)
    static let terminalMuted = Color(red: 157/255, green: 165/255, blue: 180/255)
    static let terminalBorder = Color.white.opacity(0.12)
    static let terminalInline = Color.white.opacity(0.08)

    enum Space {
        static let tiny: CGFloat = 4
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let card: CGFloat = 16
        static let gutter: CGFloat = 20
        static let section: CGFloat = 24
        static let reading: CGFloat = 32
    }
    enum Radius {
        static let small: CGFloat = 10
        static let card: CGFloat = 18
        static let dock: CGFloat = 26
    }
    static let touch: CGFloat = 44
    static let readingWidth: CGFloat = 800
    static func mono(_ style: Font.TextStyle = .caption, weight: Font.Weight = .regular) -> Font {
        .system(style, design: .monospaced, weight: weight)
    }
    static func motion(_ reduced: Bool, duration: Double = 0.22) -> Animation? {
        reduced ? nil : .easeInOut(duration: duration)
    }
}

struct AGScreen: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(AGTheme.canvas.ignoresSafeArea())
            .foregroundStyle(AGTheme.text)
            .tint(AGTheme.action)
            .modifier(AGBarMaterial(navigation: true))
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

/// One transparency policy for navigation chrome and full-width bottom bars.
struct AGBarMaterial: ViewModifier {
    var navigation = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @ViewBuilder func body(content: Content) -> some View {
        if navigation {
            if opaque { content.toolbarBackground(AGTheme.surface, for: .navigationBar) }
            else { content.toolbarBackground(.ultraThinMaterial, for: .navigationBar) }
        } else {
            content.background {
                if opaque { AGTheme.surface.ignoresSafeArea(edges: .bottom) }
                else { Rectangle().fill(.ultraThinMaterial).ignoresSafeArea(edges: .bottom) }
            }
        }
    }
}

struct AGSurface: ViewModifier {
    var radius: CGFloat = AGTheme.Radius.card
    func body(content: Content) -> some View {
        content.background(AGTheme.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(AGTheme.border, lineWidth: 1))
    }
}

struct AGGlass: ViewModifier {
    var radius: CGFloat = AGTheme.Radius.card
    @Environment(\.accessibilityReduceTransparency) private var opaque
    func body(content: Content) -> some View {
        content.background {
            if opaque { RoundedRectangle(cornerRadius: radius, style: .continuous).fill(AGTheme.surface) }
            else { RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.ultraThinMaterial) }
        }.overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(AGTheme.border, lineWidth: 1))
    }
}

extension View {
    func agScreen() -> some View { modifier(AGScreen()) }
    func agSurface(radius: CGFloat = AGTheme.Radius.card) -> some View { modifier(AGSurface(radius: radius)) }
    func agGlass(radius: CGFloat = AGTheme.Radius.card) -> some View { modifier(AGGlass(radius: radius)) }
}
