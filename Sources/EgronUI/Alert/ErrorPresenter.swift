import AppKit
import Observation

/// Shows `AppModel.lastError` where the user is: as a sheet on Egron's frontmost window (the rule editor, the main
/// window, Settings), or on its own when none is open and the menu bar or the connection alert raised it. An error
/// raised while Egron is in the background waits on a visible window, or until Egron is next used, without taking focus.
public final class ErrorPresenter {
    private let model: AppModel
    private var isShowing = false
    private var activation: NSObjectProtocol?

    public init(model: AppModel) { self.model = model }

    public func start() { track() }

    private func track() {
        let error = withObservationTracking { model.lastError } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        if let error { present(error) }
    }

    private func present(_ error: ModelError) {
        guard !isShowing else { return }
        // The window being used first (a sheet counts as its window), then Egron's frontmost.
        var key = NSApp.keyWindow
        while let parent = key?.sheetParent { key = parent }
        let host = ([key].compactMap { $0 } + NSApp.orderedWindows).first {
            Self.hosts(isVisible: $0.isVisible, isTitled: $0.styleMask.contains(.titled), isPanel: $0 is NSPanel,
                       isSheet: $0.isSheet, level: $0.level)
        }
        let inUse = NSApp.isActive || NSApp.keyWindow != nil
        // A sheet on a visible window never takes focus; standing alone it does, so only while Egron is in use.
        if let host {
            isShowing = true
            // Raised from the connection alert, which does not activate Egron: bring the window forward.
            if inUse { NSApp.activate(); host.makeKeyAndOrderFront(nil) }
            // Over a sheet already open there (Tidy Up, Subscribe), not queued behind it.
            var target = host
            while let sheet = target.attachedSheet { target = sheet }
            alert(for: error).beginSheetModal(for: target) { [weak self] _ in self?.dismissed(error) }
        } else if inUse {
            isShowing = true
            // Run from the run loop rather than inside a main queue block, meant to let main queue work go on during the modal loop.
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    NSApp.activate()
                    _ = self.alert(for: error).runModal()
                    self.dismissed(error)
                }
            }
        } else {
            guard activation == nil else { return }
            activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let token = self.activation { NotificationCenter.default.removeObserver(token) }
                    self.activation = nil
                    if let error = self.model.lastError { self.present(error) }
                }
            }
        }
    }

    private func dismissed(_ error: ModelError) {
        isShowing = false
        if model.lastError?.id == error.id { model.lastError = nil }
        else if let next = model.lastError { present(next) }
    }

    private func alert(for error: ModelError) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString(error.title, comment: "Error title")
        alert.informativeText = NSLocalizedString(error.message, comment: "Error details")
        alert.addButton(withTitle: String(localized: "OK"))
        return alert
    }

    /// A window the user works in: not the connection alert or menu bar panels, which close or float over the sheet.
    static func hosts(isVisible: Bool, isTitled: Bool, isPanel: Bool, isSheet: Bool, level: NSWindow.Level) -> Bool {
        DockIconController.keepsDockIcon(isPanel: isPanel, isTitled: isTitled, isVisible: isVisible, isMiniaturized: false)
            && !isSheet && level.rawValue <= NSWindow.Level.floating.rawValue
    }
}
