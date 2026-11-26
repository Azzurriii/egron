import SwiftUI
import EgronCore

/// The icons a profile can use. `Profile` stores only an SF Symbol name (there is no colour field), so each icon
/// carries a fixed tile colour and choosing an icon chooses the colour too.
enum ProfileAppearance {
    struct Option: Identifiable, Hashable {
        let symbol: String
        let title: String
        let color: GroupColor
        var id: String { symbol }
    }

    static let options: [Option] = [
        Option(symbol: "house.fill", title: "Home", color: .blue),
        Option(symbol: "briefcase.fill", title: "Briefcase", color: .indigo),
        Option(symbol: "building.2.fill", title: "Office building", color: .teal),
        Option(symbol: "wifi", title: "Wi-Fi", color: .orange),
        Option(symbol: "chevron.left.forwardslash.chevron.right", title: "Code", color: .purple),
        Option(symbol: "shield.lefthalf.filled", title: "Shield", color: .green),
        Option(symbol: "lock.fill", title: "Lock", color: .red),
        Option(symbol: "person.crop.circle", title: "Person", color: .pink),
        Option(symbol: "laptopcomputer", title: "Laptop", color: .indigo),
        Option(symbol: "airplane", title: "Travel", color: .blue),
        Option(symbol: "tram.fill", title: "Commute", color: .teal),
        Option(symbol: "cup.and.saucer.fill", title: "Café", color: .orange),
        Option(symbol: "graduationcap.fill", title: "School", color: .purple),
        Option(symbol: "gamecontroller.fill", title: "Games", color: .green),
        Option(symbol: "hammer.fill", title: "Tools", color: .red),
        Option(symbol: "globe", title: "Globe", color: .pink),
    ]

    static func option(for symbol: String) -> Option? { options.first { $0.symbol == symbol } }

    /// Tile colour for an icon; the accent colour for a symbol outside the palette.
    static func color(for symbol: String) -> Color {
        option(for: symbol).map { Theme.color(for: $0.color) } ?? Theme.accent
    }
}

/// Rounded coloured tile with a white symbol (the profile's identity in the list and the editor).
struct ProfileIconTile: View {
    let symbol: String
    var size: CGFloat = 32

    var body: some View {
        RoundedRectangle(cornerRadius: size * Theme.Radius.tile, style: .continuous)
            .fill(ProfileAppearance.color(for: symbol).gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}
