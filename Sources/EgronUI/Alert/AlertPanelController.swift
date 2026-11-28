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
    private var observing = false
    /// Set when an alert is due before its card has been measured (the first show): the panel then shows as soon
    /// as the card reports its size.
    private var showWhenSized = false

    public init(model: AppModel) { self.model = model }

    /// Starts observing the queue. Call once at launch.
    public func start() {
        guard !observing else { return }
        observing = true
        track()
    }

    public func stop() {
        observing = false
        panel?.orderOut(nil)
    }

    /// Reads the queue size and the alerts setting, acts on them, and re-arms when either changes.
    private func track() {
        guard observing else { return }
        let (count, enabled) = withObservationTracking {
            (model.pendingAlerts.count, model.settings.showAlerts)
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        update(count: count, enabled: enabled)
    }

    private func update(count: Int, enabled: Bool) {
        guard count > 0, enabled else { showWhenSized = false; panel?.orderOut(nil); return }
        let p = panel ?? makePanel()
        guard !p.isVisible else { return }
        let size = p.contentViewController?.view.fittingSize ?? .zero
        if size.width >= 1, size.height >= 1 { show(p, size: size) } else { showWhenSized = true }
    }

    /// Sizes and places the panel before it is on screen, so its first display is already at the final frame.
    private func show(_ p: AlertPanel, size: CGSize) {
        showWhenSized = false
        p.setContentSize(size)
        position(p)
        p.orderFrontRegardless()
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
        // The hosting controller does not size the window. When it did, a change between "no alert" (zero size)
        // and a card resized the window from inside a display pass, which displayed and resized again, back and
        // forth, until the stack overflowed. The card reports its size and the panel follows on the next turn.
        let view = ConnectionAlertView(onCardSize: { [weak self] size in
            DispatchQueue.main.async { self?.fit(to: size) }
        })
        let host = NSHostingController(rootView: view.environment(model))
        host.sizingOptions = []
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
        if let moved = p.userMovedTopLeft { p.setFrameTopLeftPoint(moved); return }
        // The connection is held until the alert is answered, so the alert is placed like a question, not like a
        // notification: centred on the screen the pointer is on, in its upper part (where system alerts sit).
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        p.setFrameTopLeftPoint(Self.alertTopLeft(size: p.frame.size, in: screen.visibleFrame))
    }

    /// Follows the card's size. While shown, the panel keeps its top edge, so "Show details" grows it downward. An
    /// empty size (no alert left) is ignored: the panel is about to hide and keeps its last frame.
    private func fit(to size: CGSize) {
        guard let p = panel, size.width >= 1, size.height >= 1 else { return }
        guard p.isVisible else {
            if showWhenSized { show(p, size: size) }
            return
        }
        let content = p.contentRect(forFrameRect: p.frame)
        guard abs(content.width - size.width) >= 0.5 || abs(content.height - size.height) >= 0.5 else { return }
        let top = p.frame.maxY
        var frame = p.frameRect(forContentRect: NSRect(origin: content.origin, size: size))
        frame.origin.y = top - frame.height
        p.setFrame(frame, display: true)
    }

    /// Top-left corner for a panel of `size` in a screen's visible frame: horizontally centred, with three tenths of
    /// the free height above it. The panel grows downward from its top edge ("Show details"), so the lower part
    /// stays free for that.
    static func alertTopLeft(size: NSSize, in visible: NSRect) -> NSPoint {
        let free = max(0, visible.height - size.height)
        return NSPoint(x: (visible.midX - size.width / 2).rounded(), y: (visible.maxY - free * 0.3).rounded())
    }
}

/// Borderless panel that can become key (so buttons and ⏎/⌘D work) without activating the app. Remembers where the
/// user dragged it, by its top-left corner, so later alerts open there whatever their height.
final class AlertPanel: NSPanel {
    var isMoving = false
    var userMovedTopLeft: NSPoint?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func mouseDragged(with event: NSEvent) { isMoving = true; super.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) {
        if isMoving { userMovedTopLeft = NSPoint(x: frame.minX, y: frame.maxY); isMoving = false }
        super.mouseUp(with: event)
    }
}
