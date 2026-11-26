import SwiftUI
import AppKit

/// One scroll-wheel or trackpad scroll event over the map, in the map's own coordinates (origin top-left).
struct MapScrollEvent {
    var location: CGPoint
    var delta: CGSize
    /// Trackpad (pixel-precise) scrolling rather than a notched wheel.
    var isPrecise: Bool
    var commandHeld: Bool
}

/// SwiftUI has no scroll-wheel gesture on macOS, so this observes scroll events that land inside its bounds.
/// It never takes part in hit-testing, so clicks, drags and hover reach the map beneath unchanged.
struct MapScrollCatcher: NSViewRepresentable {
    /// Return true when the event was used (it is then not passed on).
    var onScroll: (MapScrollEvent) -> Bool

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { view.onScroll = onScroll }

    static func dismantleNSView(_ view: CatcherView, coordinator: ()) { view.removeMonitor() }

    final class CatcherView: NSView {
        var onScroll: ((MapScrollEvent) -> Bool)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                // AppKit delivers local monitors on the main thread; NSEvent is not Sendable, so hand it over unchecked.
                nonisolated(unsafe) let event = event
                let consumed = MainActor.assumeIsolated { self?.consume(event) ?? false }
                return consumed ? nil : event
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// True when the event was inside the map and used for panning or zooming.
        private func consume(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, !isHiddenOrHasHiddenAncestor else { return false }
            let p = convert(event.locationInWindow, from: nil)
            guard bounds.contains(p) else { return false }
            let top = CGPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y)
            return onScroll?(MapScrollEvent(location: top, delta: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY),
                                                isPrecise: event.hasPreciseScrollingDeltas,
                                                commandHeld: event.modifierFlags.contains(.command))) ?? false
        }
    }
}
