import SwiftUI
import AppKit
import EgronCore

/// Semantic colours, spacing and typography. Never hard-code light-mode hexes in screens: use these
/// (system colours adapt to light, dark and increased contrast).
public enum Theme {
    // MARK: Colours (system, adaptive)
    /// Allowed / success (system green).
    public static let allowed = Color.green
    /// Denied / destructive (system red).
    public static let denied = Color.red
    /// Incoming traffic (system blue).
    public static let incoming = Color.blue
    /// Outgoing traffic (system orange).
    public static let outgoing = Color.orange
    /// Accent: the user's system accent (blue by default).
    public static let accent = Color.accentColor
    /// Attention that is not an error (suggestions, update available).
    public static let attention = Color.orange
    public static let secondaryText = Color.secondary
    /// Card / grouped-content background.
    public static let cardBackground = Color(nsColor: .controlBackgroundColor)
    /// Window background behind cards.
    public static let canvas = Color(nsColor: .windowBackgroundColor)
    /// Hairline separators.
    public static let hairline = Color(nsColor: .separatorColor)

    /// Colour for a rule group dot.
    public static func color(for group: GroupColor) -> Color {
        switch group {
        case .blue: .blue; case .purple: .purple; case .orange: .orange; case .gray: .gray; case .green: .green
        case .red: .red; case .teal: .teal; case .pink: .pink; case .indigo: .indigo; case .yellow: .yellow
        }
    }

    /// Colour for an app's letter tile (`#RRGGBB`). Brand tile colours are fixed and saturated, text on them is white.
    public static func tileColor(_ hex: String) -> Color { Color(hex: hex) }

    // MARK: Spacing and shape
    public enum Spacing {
        public static let xxs: CGFloat = 2
        public static let xs: CGFloat = 4
        public static let s: CGFloat = 8
        public static let m: CGFloat = 12
        public static let l: CGFloat = 16
        public static let xl: CGFloat = 24
        public static let xxl: CGFloat = 32
        /// Padding around the content of a screen (cards, tables and strips): the same on every screen.
        public static let screen: CGFloat = 16
    }
    public enum Radius {
        /// Cards: 12 to 16pt.
        public static let card: CGFloat = 14
        public static let small: CGFloat = 8
        /// Soft panels in the menu bar window.
        public static let panel: CGFloat = 16
        public static let tile: CGFloat = 0.24   // multiplied by tile size
        /// Pill controls use `Capsule()`.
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
    /// Monospaced for hosts, addresses, paths and ports.
    static let egMono = Font.system(.body, design: .monospaced)
    static let egMonoSmall = Font.system(.callout, design: .monospaced)
    /// Screen titles in the toolbar.
    /// Section headings inside inspectors and cards.
    static let egSectionTitle = Font.system(.subheadline, design: .default, weight: .semibold)
    /// Big numbers in stat tiles.
    static let egStat = Font.system(size: 26, weight: .semibold, design: .default).monospacedDigit()
}

public extension View {
    /// Tabular (fixed-width) digits so columns of numbers align and do not jitter while updating.
    func tabularNumbers() -> some View { monospacedDigit() }

    /// Floating Liquid Glass surface (alerts, floating bars). Use sparingly; lists and cards stay opaque.
    /// Before macOS 26 it is the system's regular material with a hairline edge.
    @ViewBuilder
    func floatingGlass(cornerRadius: CGFloat = Theme.Radius.floating) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
        }
    }

    /// Liquid Glass button style on macOS 26, bordered before it. `prominent` is the filled style for the main action.
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }
}
