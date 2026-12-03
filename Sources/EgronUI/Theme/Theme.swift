import SwiftUI
import AppKit
import EgronCore

/// Semantic colours, spacing and typography; system colours adapt to light, dark and increased contrast.
public enum Theme {
    public static let allowed = Color.green
    public static let denied = Color.red
    public static let incoming = Color.blue
    public static let outgoing = Color.orange
    public static let accent = Color.accentColor
    public static let attention = Color.orange
    public static let secondaryText = Color.secondary
    public static let cardBackground = Color(nsColor: .controlBackgroundColor)
    public static let canvas = Color(nsColor: .windowBackgroundColor)
    public static let hairline = Color(nsColor: .separatorColor)

    public static func color(for group: GroupColor) -> Color {
        switch group {
        case .blue: .blue; case .purple: .purple; case .orange: .orange; case .gray: .gray; case .green: .green
        case .red: .red; case .teal: .teal; case .pink: .pink; case .indigo: .indigo; case .yellow: .yellow
        }
    }

    /// Colour for an app's letter tile. Brand tile colours are fixed and saturated, with white text.
    public static func tileColor(_ hex: String) -> Color { Color(hex: hex) }

    public enum Spacing {
        public static let xxs: CGFloat = 2
        public static let xs: CGFloat = 4
        public static let s: CGFloat = 8
        public static let m: CGFloat = 12
        public static let l: CGFloat = 16
        public static let xl: CGFloat = 24
        public static let xxl: CGFloat = 32
        public static let screen: CGFloat = 16
    }
    public enum Radius {
        public static let card: CGFloat = 14
        public static let small: CGFloat = 8
        public static let panel: CGFloat = 16
        public static let tile: CGFloat = 0.24   // fraction of the tile size
        public static let floating: CGFloat = 22
    }
}

public extension Color {
    /// `#RRGGBB` or `RRGGBB`. Falls back to gray.
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { self = .gray; return }
        self.init(.sRGB, red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255, opacity: 1)
    }
}

public extension Font {
    static let egMono = Font.system(.body, design: .monospaced)
    static let egMonoSmall = Font.system(.callout, design: .monospaced)
    static let egSectionTitle = Font.system(.subheadline, design: .default, weight: .semibold)
    static let egStat = Font.system(size: 26, weight: .semibold, design: .default).monospacedDigit()
}

public extension View {
    func tabularNumbers() -> some View { monospacedDigit() }

    /// Liquid Glass on macOS 26, the regular material with a hairline edge before. Lists and cards stay opaque.
    /// `liftedShadow` only matters on macOS 26, where glass has no shadow of its own: set it for glass that floats
    /// alone, like the alert card. The material before macOS 26 always has the shadow.
    @ViewBuilder
    func floatingGlass(cornerRadius: CGFloat = Theme.Radius.floating, liftedShadow: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            if liftedShadow {
                glassEffect(.regular, in: shape).floatingShadow()
            } else {
                glassEffect(.regular, in: shape)
            }
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 0.5))
                .floatingShadow()
        }
    }

    private func floatingShadow() -> some View { shadow(color: .black.opacity(0.18), radius: 18, y: 8) }

    /// Liquid Glass button style, bordered before macOS 26.
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }
}
