import SwiftUI
import EgronCore

/// Compact bidirectional rates. Fixed value and unit widths keep the menu bar item stable as numbers change.
struct MenuBarSpeedLabel: View {
    let received: Double
    let sent: Double

    var body: some View {
        HStack(spacing: 6) {
            rate("↓", value: received)
            rate("↑", value: sent)
        }
    }

    private func rate(_ arrow: String, value: Double) -> some View {
        let parts = Formatting.rateParts(value)
        return HStack(spacing: 2) {
            Text(arrow)
            Text(parts.value)
                .frame(width: 26, alignment: .trailing)
            Text(parts.unit)
                .frame(width: 25, alignment: .leading)
        }
    }

    static func text(received: Double, sent: Double) -> String {
        "↓ \(Formatting.rate(received)) ↑ \(Formatting.rate(sent))"
    }

    static func accessibilityText(received: Double, sent: Double) -> String {
        "Download \(Formatting.rate(received)), upload \(Formatting.rate(sent))"
    }
}
