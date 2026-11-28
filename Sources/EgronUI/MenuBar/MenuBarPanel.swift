import SwiftUI
import AppKit
import EgronCore

/// Fixed dimensions: the panel never changes size, so every section is always present and reserves its space.
enum MenuBarMetrics {
    static let width: CGFloat = 344
    static let padding: CGFloat = 14
    static let spacing: CGFloat = 8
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
        // Navigation methods open the main window through `windowOpener`, so it must be installed.
        .onAppear { if model.windowOpener == nil { model.installWindowOpener(openWindow) } }
    }
}

public struct MenuBarIcon: View {
    public init() {}
    public var body: some View {
        Image(nsImage: EgronMark.menuBarImage(height: 15)).accessibilityLabel("Egron")
    }
}

#Preview("Menu bar panel") { MenuBarPanel().environment(AppModel.preview) }
