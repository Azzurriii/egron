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
    static let pause: CGFloat = 48
    static let footer: CGFloat = 32

    static let cardInsetTop: CGFloat = 10
    static let cardInsetBottom: CGFloat = 8
    static let cardTitle: CGFloat = 22
    static let deniedRow: CGFloat = 36
    static let activeRow: CGFloat = 28
    static var denied: CGFloat { cardInsetTop + cardTitle + CGFloat(rowCount) * deniedRow + cardInsetBottom }
    static var mostActive: CGFloat { cardInsetTop + cardTitle + CGFloat(rowCount) * activeRow + cardInsetBottom }

    static var contentHeight: CGFloat {
        let sections = [header, traffic, mode, profile, pause, denied, mostActive, footer]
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
            MenuBarPauseRow()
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
    @Environment(AppModel.self) private var model: AppModel?

    public init() {}

    private var isPaused: Bool { model.map { $0.pause != nil && $0.status.isFiltering } ?? false }

    public var body: some View {
        if let model, model.lockdown {
            Image(systemName: model.status.isFiltering ? "lock.shield.fill" : "exclamationmark.shield")
                .accessibilityLabel(model.status.isFiltering ? "Egron, Lockdown" : "Egron, Lockdown requested, filter unavailable")
        } else if let model, model.settings.showNetworkSpeed {
            let layout = MenuBarSpeedImage.Layout(model.settings)
            // A graph-only history should not redraw on every live rate change.
            let history: [RatePoint] = switch layout.graph {
            case .activityBars: model.activityHistory
            case .lines, .bars, .stream: model.speedHistory
            case .trafficMeter, nil: []
            }
            let current = layout.usesLiveRate ? model.menuBarRate : RatePoint(received: 0, sent: 0)
            let image = MenuBarSpeedImage.image(history: history, current: current, layout: layout, mode: model.mode,
                                                status: model.status, paused: isPaused)
            Image(nsImage: image).accessibilityLabel(image.accessibilityDescription ?? "Egron")
        } else {
            Image(nsImage: Self.image(paused: isPaused))
                .accessibilityLabel(isPaused ? String(localized: "Egron, protection paused") : "Egron")
        }
    }

    private static func image(paused: Bool) -> NSImage {
        guard paused else { return EgronMark.menuBarImage(height: 15) }
        let height: CGFloat = 15
        let size = NSSize(width: height * EgronMark.viewBox.width / EgronMark.viewBox.height, height: height)
        let image = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.4).cgColor)
            ctx.setLineWidth(EgronMark.strokeWidth * height / EgronMark.viewBox.height)
            ctx.setLineJoin(.round)
            ctx.addPath(EgronMark().path(in: rect).cgPath)
            ctx.strokePath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = String(localized: "Egron, protection paused")
        return image
    }
}

#Preview("Menu bar panel") { MenuBarPanel().environment(AppModel.preview) }
