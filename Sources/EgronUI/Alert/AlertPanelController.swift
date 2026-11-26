import SwiftUI
import AppKit
import Observation
import EgronCore

/// The floating alert panel: a non-activating `NSPanel` that stays above other windows and works when the main
/// window is closed. It shows whenever `AppModel.pendingAlerts` is non-empty (and `settings.showAlerts` is on) and
/// hides when the queue empties. When it appears it becomes the key window, so ⏎ (Allow) and ⌘D (Deny) work at once,
/// unless the user is typing in one of Egron's own text fields. The alert sound is played by the model when a new
/// alert is queued. Content is `ConnectionAlertView`.
@MainActor
public final class AlertPanelController {
    private let model: AppModel
    private var panel: AlertPanel?
    private var observation: Task<Void, Never>?
    private var resizeObserver: NSObjectProtocol?

    public init(model: AppModel) { self.model = model }

    /// Starts observing the queue. Call once at launch.
    public func start() {
        guard observation == nil else { return }
        observation = Task { [weak self] in
            guard let model = self?.model else { return }
            let changes = Observations { (model.pendingAlerts.count, model.settings.showAlerts) }
            for await (count, enabled) in changes {
                self?.update(count: count, enabled: enabled)
            }
        }
    }

    public func stop() {
        observation?.cancel(); observation = nil
        panel?.orderOut(nil)
    }

    private func update(count: Int, enabled: Bool) {
        guard count > 0, enabled else { panel?.orderOut(nil); return }
        let p = panel ?? makePanel()
        guard !p.isVisible else { return }
        p.orderFrontRegardless()
        position(p)
        if !isTypingInOwnTextField { p.makeKey() }
    }

    /// True when the key window is one of Egron's own windows with a text field being edited (search field, rule
    /// editor): the panel then waits to be clicked instead of taking the keyboard away mid-word.
    private var isTypingInOwnTextField: Bool {
        guard NSApp.isActive, let window = NSApp.keyWindow, window !== panel else { return false }
        return (window.firstResponder as? NSText)?.isFieldEditor == true
    }

    private func makePanel() -> AlertPanel {
        let host = NSHostingController(rootView: ConnectionAlertView().environment(model))
        host.sizingOptions = [.preferredContentSize]
        // The non-activating style must be given at creation for the window server to honour it.
        let p = AlertPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                           backing: .buffered, defer: true)
        p.contentViewController = host
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel("Egron connection alert")
        panel = p
        // Keep the panel anchored to the top right when its content changes height.
        resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: p, queue: .main) { [weak self, weak p] _ in
            MainActor.assumeIsolated { if let p, let self, !p.isMoving { self.position(p) } }
        }
        return p
    }

    private func position(_ p: AlertPanel) {
        if let moved = p.userMovedOrigin { p.setFrameOrigin(moved); return }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let v = screen.visibleFrame
        p.setFrameTopLeftPoint(NSPoint(x: v.maxX - p.frame.width - 16, y: v.maxY - 12))
    }
}

/// Borderless panel that can become key (so buttons and ⏎/⌘D work) without activating the app.
final class AlertPanel: NSPanel {
    var isMoving = false
    var userMovedOrigin: NSPoint?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func mouseDragged(with event: NSEvent) { isMoving = true; super.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) {
        if isMoving { userMovedOrigin = frame.origin; isMoving = false }
        super.mouseUp(with: event)
    }
}
