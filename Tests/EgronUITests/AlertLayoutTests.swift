import AppKit
import SwiftUI
import Testing
import EgronCore
@testable import EgronUI

/// The alert card is 464 pt wide whatever the host name is, and none of its controls may reach past it.
/// The hosted view is the card plus the clear margin that holds its shadow.
@MainActor
@Suite("Alert layout") struct AlertLayoutTests {
    nonisolated static let longHost = "gcs-eu-00002-of-00403.europe-west4-a.content-storage-upload.googleapis.com"

    /// The size the card reports to `AlertPanelController`, which sizes the panel to it.
    private final class Reported { var size = CGSize.zero }

    /// Hosts the alert the way `AlertPanelController` does, without the window being sized by the hosting view.
    private func host(_ alerts: [PendingAlert]) -> (AppModel, NSHostingView<AnyView>, NSWindow, Reported) {
        _ = NSApplication.shared
        let model = AppModel(store: try! Store(location: .memory), alertQueue: AlertQueue())
        for alert in alerts { model.enqueueAlert(alert) }
        let reported = Reported()
        let view = NSHostingView(rootView: AnyView(ConnectionAlertView(onCardSize: { reported.size = $0 }).environment(model)))
        view.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 660), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        settle(view)
        return (model, view, window, reported)
    }

    private func settle(_ view: NSView) {
        for _ in 0..<6 { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        view.layoutSubtreeIfNeeded()
    }

    private func controls(in view: NSView) -> [NSControl] {
        ((view as? NSControl).map { [$0] } ?? []) + view.subviews.flatMap(controls(in:))
    }

    static let panelWidth = 464 + 2 * ConnectionAlertView.shadowMargin

    /// How far any control reaches past the left or right edge of the card, in points.
    private func overflow(of view: NSView) -> CGFloat {
        let card = view.bounds.insetBy(dx: ConnectionAlertView.shadowMargin, dy: 0)
        return controls(in: view).map { control in
            let frame = control.convert(control.bounds, to: view)
            return max(card.minX - frame.minX, frame.maxX - card.maxX, 0)
        }.max() ?? 0
    }

    private func alert(host: String?, ip: String = "203.0.113.7") -> PendingAlert {
        PendingAlert(app: T.slack, endpoint: Endpoint(host: host, ip: ip, port: 443, transport: .udp))
    }

    @Test(arguments: [longHost, "wss.chat.example", "chat.example", nil] as [String?])
    func controlsStayInsideTheCard(host name: String?) {
        let (_, view, window, reported) = host([alert(host: name)])
        defer { window.orderOut(nil) }
        #expect(!controls(in: view).isEmpty)
        #expect(reported.size.width == Self.panelWidth)
        #expect(overflow(of: view) == 0)
    }

    @Test func switchingBetweenAlertsKeepsTheCardWidth() {
        let (model, view, window, reported) = host([alert(host: "wss.chat.example"), alert(host: Self.longHost, ip: "203.0.113.8")])
        defer { window.orderOut(nil) }
        #expect(model.pendingAlerts.count == 2)
        let size = reported.size
        #expect(size.width == Self.panelWidth && size.height > 0)
        for _ in 0..<3 {
            model.showNextAlert()
            settle(view)
            #expect(overflow(of: view) == 0)
            #expect(reported.size == size)
        }
    }
}
