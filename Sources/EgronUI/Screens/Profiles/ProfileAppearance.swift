import SwiftUI
import EgronCore

/// Icons a profile can use. `Profile` stores only a symbol name, so each icon carries its own tile colour.
enum ProfileAppearance {
    struct Option: Identifiable, Hashable {
        let symbol: String
        let title: String
        let color: GroupColor
        var id: String { symbol }
    }

    static let options: [Option] = [
        Option(symbol: "house.fill", title: String(localized: "Home", comment: "The name of a profile icon."), color: .blue),
        Option(symbol: "briefcase.fill", title: String(localized: "Briefcase", comment: "The name of a profile icon."), color: .indigo),
        Option(symbol: "building.2.fill", title: String(localized: "Office building", comment: "The name of a profile icon."), color: .teal),
        Option(symbol: "wifi", title: String(localized: "Wi-Fi", comment: "The name of a profile icon."), color: .orange),
        Option(symbol: "chevron.left.forwardslash.chevron.right", title: String(localized: "Code", comment: "The name of a profile icon."), color: .purple),
        Option(symbol: "shield.lefthalf.filled", title: String(localized: "Shield", comment: "The name of a profile icon."), color: .green),
        Option(symbol: "lock.fill", title: String(localized: "Lock", comment: "The name of a profile icon."), color: .red),
        Option(symbol: "person.crop.circle", title: String(localized: "Person", comment: "The name of a profile icon."), color: .pink),
        Option(symbol: "laptopcomputer", title: String(localized: "Laptop", comment: "The name of a profile icon."), color: .indigo),
        Option(symbol: "airplane", title: String(localized: "Travel", comment: "The name of a profile icon."), color: .blue),
        Option(symbol: "tram.fill", title: String(localized: "Commute", comment: "The name of a profile icon."), color: .teal),
        Option(symbol: "cup.and.saucer.fill", title: String(localized: "Café", comment: "The name of a profile icon."), color: .orange),
        Option(symbol: "graduationcap.fill", title: String(localized: "School", comment: "The name of a profile icon."), color: .purple),
        Option(symbol: "gamecontroller.fill", title: String(localized: "Games", comment: "The name of a profile icon."), color: .green),
        Option(symbol: "hammer.fill", title: String(localized: "Tools", comment: "The name of a profile icon."), color: .red),
        Option(symbol: "globe", title: String(localized: "Globe", comment: "The name of a profile icon."), color: .pink),
    ]

    static func option(for symbol: String) -> Option? { options.first { $0.symbol == symbol } }

    static func color(for symbol: String) -> Color {
        option(for: symbol).map { Theme.color(for: $0.color) } ?? Theme.accent
    }
}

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
