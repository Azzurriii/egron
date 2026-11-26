import SwiftUI
import AppKit
import EgronCore

/// The panel never changes size while it is open: one width, one height, every section always present. Each
/// section owns a fixed frame sized for a fixed number of rows, text that can wrap reserves its lines, and what is
/// missing (no denied connections, no profiles, protection off) is shown inside the same frame.
enum MenuBarMetrics {
    static let width: CGFloat = 344
    static let padding: CGFloat = 14
    static let spacing: CGFloat = 8
    /// Rows in "Recently Denied" and "Most Active Now". Never more, never fewer slots.
    static let rowCount = 3

    static let header: CGFloat = 48
    static let traffic: CGFloat = 80
    static let sparkline: CGFloat = 36
    static let mode: CGFloat = 128
    static let profile: CGFloat = 48
    static let footer: CGFloat = 32

    static let cardInsetTop: CGFloat = 10
    static let cardInsetBottom: CGFloat = 8
    static let cardTitle: CGFloat = 22
    static let deniedRow: CGFloat = 36
    static let activeRow: CGFloat = 28
    static var denied: CGFloat { cardInsetTop + cardTitle + CGFloat(rowCount) * deniedRow + cardInsetBottom }
    static var mostActive: CGFloat { cardInsetTop + cardTitle + CGFloat(rowCount) * activeRow + cardInsetBottom }

    static var contentHeight: CGFloat {
        let sections = [header, traffic, mode, profile, denied, mostActive, footer]
        return sections.reduce(0, +) + spacing * CGFloat(sections.count - 1)
    }
    static var height: CGFloat { contentHeight + padding * 2 }
}

/// The content of the menu bar extra window: status and filter switch, live traffic, operating mode, profile,
/// recently denied connections, the busiest apps and shortcuts into the main window.
/// Everything is read from and written through `AppModel`. The size is fixed (`MenuBarMetrics`).
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: MenuBarMetrics.spacing) {
            MenuBarHeader()
            MenuBarTrafficCard()
            MenuBarModeCard()
            MenuBarProfileRow()
            MenuBarRecentlyDenied()
            MenuBarMostActive()
            MenuBarFooter()
        }
        .padding(MenuBarMetrics.padding)
        .frame(width: MenuBarMetrics.width, height: MenuBarMetrics.height, alignment: .top)
        // The model's navigation methods open the main window through `windowOpener`; make sure it exists.
        .onAppear { if model.windowOpener == nil { model.installWindowOpener(openWindow) } }
    }
}

/// The menu bar icon (template image, adapts to the menu bar appearance).
public struct MenuBarIcon: View {
    public init() {}
    public var body: some View {
        Image(nsImage: EgronMark.menuBarImage(height: 15)).accessibilityLabel("Egron")
    }
}

#Preview("Menu bar panel") { MenuBarPanel().environment(AppModel.preview) }
