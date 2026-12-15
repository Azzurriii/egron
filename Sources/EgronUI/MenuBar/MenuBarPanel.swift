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

/// The menu bar item: the Egron mark, or the details image (`MenuBarSpeedImage`). The mark is dimmed while
/// protection is paused, and its egress line is dashed while the filter is not active. Same size either way, so
/// nothing shifts.
public struct MenuBarIcon: View {
    @Environment(AppModel.self) private var model: AppModel?

    public init() {}

    private var isPaused: Bool { model.map { $0.pause != nil && $0.status.isFiltering } ?? false }

    public var body: some View {
        let paused = isPaused
        let status = model?.status ?? .active
        if let model, model.settings.showNetworkSpeed {
            Image(nsImage: MenuBarSpeedImage.image(history: model.speedHistory, received: model.liveInRate, sent: model.liveOutRate,
                                                   layout: .init(model.settings), status: status, paused: paused))
                .accessibilityLabel(MenuBarSpeedImage.accessibilityText(received: model.liveInRate, sent: model.liveOutRate,
                                                                        status: status, paused: paused))
        } else {
            Image(nsImage: Self.image(paused: paused, filtering: status.isFiltering))
                .accessibilityLabel(Self.accessibilityText(status: status, paused: paused))
        }
    }

    static func accessibilityText(status: FilterStatus, paused: Bool) -> String {
        "Egron, \(paused ? "Protection paused" : status.text)"
    }

    static func image(paused: Bool, filtering: Bool) -> NSImage {
        let height: CGFloat = 15
        guard paused || !filtering else { return EgronMark.menuBarImage(height: height) }
        let size = NSSize(width: height * EgronMark.viewBox.width / EgronMark.viewBox.height, height: height)
        let lineWidth = EgronMark.strokeWidth * height / EgronMark.viewBox.height
        let image = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(paused ? 0.4 : 1).cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineJoin(.round)
            ctx.addPath(EgronMark(includesEgress: filtering).path(in: rect).cgPath)
            ctx.strokePath()
            if !filtering {
                ctx.setLineDash(phase: lineWidth * 0.4, lengths: [lineWidth * 0.4, lineWidth * 0.4])
                ctx.addPath(EgronMark().egressPath(in: rect).cgPath)
                ctx.strokePath()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Egron"
        return image
    }
}

#Preview("Menu bar panel") { MenuBarPanel().environment(AppModel.preview) }
