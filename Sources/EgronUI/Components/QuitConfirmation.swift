import AppKit
import EgronCore

extension AppModel {
    /// With no app connected the filter allows what it would have asked about, so quitting turns Alert mode into
    /// Silent Allow for new connections. Rules keep applying.
    public var quittingStopsAlerts: Bool {
        status == .active && filterEnabled && mode == .alert && settings.showAlerts
    }

    /// Quits Egron, asking first when quitting stops alerts. Used by ⌘Q and the menu bar panel; quitting from the
    /// Dock, at logout or for an update does not ask.
    public func quit() {
        if quittingStopsAlerts {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Quit Egron?"
            alert.informativeText = "Rules keep applying, but new connections that would show an alert are allowed until Egron opens again."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        NSApp.terminate(nil)
    }
}
