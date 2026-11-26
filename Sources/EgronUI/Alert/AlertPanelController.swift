import SwiftUI
import AppKit
import Observation
import EgronCore

/// The floating alert panel: a non-activating `NSPanel` that stays above other windows and works when the main
/// window is closed. It shows whenever `AppModel.pendingAlerts` is non-empty (and `settings.showAlerts` is on) and
/// hides when the queue empties. It takes the keyboard (so ⏎ allows and ⌘D denies) only when Egron is the app in
/// front and the user is not typing in one of its text fields. While another app is in front the panel shows above
/// it without becoming key, so a Return typed there can never answer the alert; a click on the panel makes it key.
/// The alert sound is played by the model when a new alert is queued. Content is `ConnectionAlertView`.
@MainActor
public final class AlertPanelController {
    private let model: AppModel
    private var panel: AlertPanel?
    private var observation: Task<Void, Never>?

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
        if Self.takesKeyboard(appIsActive: NSApp.isActive, typingInOwnTextField: isTypingInOwnTextField) { p.makeKey() }
    }

    /// Whether a newly shown alert may become the key window. Never while another app is in front: its keystrokes
    /// (Return above all, which is Allow) must keep going to it.
    static func takesKeyboard(appIsActive: Bool, typingInOwnTextField: Bool) -> Bool {
        appIsActive && !typingInOwnTextField
    }

    /// True when the key window is one of Egron's own windows with a text field being edited (search field, rule
    /// editor): the panel then waits to be clicked instead of taking the keyboard away mid-word.
    private var isTypingInOwnTextField: Bool {
        guard let window = NSApp.keyWindow, window !== panel else { return false }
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
        return p
    }

    private func position(_ p: AlertPanel) {
        if let moved = p.userMovedOrigin { p.setFrameOrigin(moved); return }
        // The connection is held until the alert is answered, so the alert is placed like a question, not like a
        // notification: centred on the screen the pointer is on, in its upper part (where system alerts sit).
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        // On the first show the panel may not have taken its content's size yet.
        if p.frame.width < 1 || p.frame.height < 1, let fitting = p.contentViewController?.view.fittingSize, fitting.width >= 1 {
            p.setContentSize(fitting)
        }
        p.setFrameTopLeftPoint(Self.alertTopLeft(size: p.frame.size, in: screen.visibleFrame))
    }

    /// Top-left corner for a panel of `size` in a screen's visible frame: horizontally centred, with three tenths of
    /// the free height above it. The panel grows downward from its top edge ("Show details"), so the lower part
    /// stays free for that.
    static func alertTopLeft(size: NSSize, in visible: NSRect) -> NSPoint {
        let free = max(0, visible.height - size.height)
        return NSPoint(x: (visible.midX - size.width / 2).rounded(), y: (visible.maxY - free * 0.3).rounded())
    }
}

/// Borderless panel that can become key (so buttons and ⏎/⌘D work) without activating the app.
///
/// When its SwiftUI content changes height, the hosting view resizes the window keeping the bottom edge. The panel
/// keeps its top edge instead, inside that same `setFrame` call. Moving the window again from a resize notification
/// starts a new layout pass from inside the hosting view's own resize, which recursed until the stack overflowed.
final class AlertPanel: NSPanel {
    var isMoving = false
    var userMovedOrigin: NSPoint?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(topAnchored(frameRect), display: flag)
    }

    override func setFrame(_ frameRect: NSRect, display displayFlag: Bool, animate animateFlag: Bool) {
        super.setFrame(topAnchored(frameRect), display: displayFlag, animate: animateFlag)
    }

    /// A content resize (same origin, new height) keeps the current top edge. Moves are passed through unchanged.
    private func topAnchored(_ r: NSRect) -> NSRect {
        guard frame.height > 0, r.origin == frame.origin, r.height != frame.height else { return r }
        var anchored = r
        anchored.origin.y = frame.maxY - r.height
        return anchored
    }
    override func mouseDragged(with event: NSEvent) { isMoving = true; super.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) {
        if isMoving { userMovedOrigin = frame.origin; isMoving = false }
        super.mouseUp(with: event)
    }
}
