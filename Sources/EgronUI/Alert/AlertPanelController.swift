import SwiftUI
import AppKit
import Observation
import EgronCore

/// The floating alert panel: a non-activating `NSPanel` shown while `AppModel.pendingAlerts` is non-empty.
/// It takes the keyboard only when Egron is frontmost and no Egron text field is being edited, so a Return
/// typed in another app cannot answer the alert.
@MainActor
public final class AlertPanelController {
    private let model: AppModel
    private var panel: AlertPanel?
    private var observing = false
    private var showWhenSized = false
    /// The alerts that were waiting when the user closed the panel; it stays closed until a new one arrives.
    private var closedAlerts: Set<UUID> = []

    public init(model: AppModel) { self.model = model }

    public func start() {
        guard !observing else { return }
        observing = true
        track()
    }

    public func stop() {
        observing = false
        panel?.orderOut(nil)
    }

    private func track() {
        guard observing else { return }
        let (ids, enabled) = withObservationTracking {
            (model.pendingAlerts.map(\.id), model.settings.showAlerts)
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        update(ids: ids, enabled: enabled)
    }

    private func update(ids: [UUID], enabled: Bool) {
        guard !ids.isEmpty, enabled else {
            showWhenSized = false
            closedAlerts = []
            if panel?.isMiniaturized == true { panel?.deminiaturize(nil) }
            panel?.orderOut(nil)
            return
        }
        guard Self.reopens(waiting: ids, closed: closedAlerts) else { return }
        closedAlerts = []
        let p = panel ?? makePanel()
        // Minimized to the Dock by the user: it stays there until they bring it back.
        guard !p.isVisible, !p.isMiniaturized else { return }
        let size = p.contentViewController?.view.fittingSize ?? .zero
        if size.width >= 1, size.height >= 1 { show(p, size: size) } else { showWhenSized = true }
    }

    private func show(_ p: AlertPanel, size: CGSize) {
        showWhenSized = false
        p.setContentSize(size)
        position(p)
        p.orderFrontRegardless()
        if Self.takesKeyboard(appIsActive: NSApp.isActive, typingInOwnTextField: isTypingInOwnTextField) { p.makeKey() }
    }

    /// After the user closed the panel, only an alert that was not waiting then brings it back.
    static func reopens(waiting: [UUID], closed: Set<UUID>) -> Bool {
        waiting.contains { !closed.contains($0) }
    }

    /// Never while another app is frontmost: its keystrokes (Return is Allow) must keep going to it.
    static func takesKeyboard(appIsActive: Bool, typingInOwnTextField: Bool) -> Bool {
        appIsActive && !typingInOwnTextField
    }

    private var isTypingInOwnTextField: Bool {
        guard let window = NSApp.keyWindow, window !== panel else { return false }
        return (window.firstResponder as? NSText)?.isFieldEditor == true
    }

    private func makePanel() -> AlertPanel {
        // A titled window gets macOS's own corners, shadow, background and window buttons. Its title is hidden: the
        // card's header sits beside the buttons instead. The window server honours `.nonactivatingPanel` only when
        // given at creation. Not resizable, so the zoom button is shown disabled.
        let p = AlertPanel(contentRect: NSRect(x: 0, y: 0, width: ConnectionAlertView.cardWidth, height: 400),
                           styleMask: [.titled, .closable, .miniaturizable, .nonactivatingPanel, .fullSizeContentView],
                           backing: .buffered, defer: true)
        p.title = String(localized: "Egron connection alert")
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        let titlebar = AlertTitlebar(
            height: p.frame.height - p.contentLayoutRect.height,
            buttonsMaxX: p.standardWindowButton(.zoomButton)?.frame.maxX ?? AlertTitlebar.standard.buttonsMaxX)

        // The hosting controller must not size the window: resizing inside a display pass loops until the stack overflows.
        let view = ConnectionAlertView(titlebar: titlebar, onCardSize: { [weak self] size in
            DispatchQueue.main.async { self?.fit(to: size) }
        })
        let host = NSHostingController(rootView: view.environment(model))
        host.sizingOptions = []
        p.contentViewController = host
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel(String(localized: "Egron connection alert"))
        // Posted synchronously, so `isPlacing` tells the controller's own moves from the user's. The next alert opens where they left it.
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: nil) { [weak p] _ in
            MainActor.assumeIsolated {
                guard let p, !p.isPlacing else { return }
                p.userMovedTopLeft = NSPoint(x: p.frame.minX, y: p.frame.maxY)
            }
        }
        // The close button puts the waiting alerts aside: the panel returns for the next new one, and the held
        // connections are denied when they time out.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: p, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.closedAlerts = Set(self.model.pendingAlerts.map(\.id))
                self.showWhenSized = false
            }
        }
        panel = p
        return p
    }

    private func position(_ p: AlertPanel) {
        if let moved = p.userMovedTopLeft { p.place { p.setFrameTopLeftPoint(moved) }; return }
        // Placed like a question, not a notification: centred on the pointer's screen, in its upper part.
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        p.place { p.setFrameTopLeftPoint(Self.alertTopLeft(size: p.frame.size, in: screen.visibleFrame)) }
    }

    /// Keeps the top edge so "Show details" grows downward. An empty size is ignored: the panel is about to hide.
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
        p.place { p.setFrame(frame, display: true) }
    }

    /// Top-left corner for a panel of `size`: horizontally centred, three tenths of the free height from the top.
    static func alertTopLeft(size: NSSize, in visible: NSRect) -> NSPoint {
        let free = max(0, visible.height - size.height)
        return NSPoint(x: (visible.midX - size.width / 2).rounded(), y: (visible.maxY - free * 0.3).rounded())
    }
}

/// Panel that can become key without activating the app; remembers where the user dragged it.
final class AlertPanel: NSPanel {
    /// True while the controller itself moves the panel, so only the user's moves are remembered.
    private(set) var isPlacing = false
    var userMovedTopLeft: NSPoint?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func place(_ move: () -> Void) {
        isPlacing = true
        defer { isPlacing = false }
        move()
    }
}
