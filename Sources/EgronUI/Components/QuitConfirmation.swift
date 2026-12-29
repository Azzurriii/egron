import AppKit
import EgronCore

extension AppModel {
    /// Quits Egron. ⌘Q and the menu bar panel come here; quitting from the Dock, at logout or for an update does not.
    /// Asks first unless the user turned that off, here with Don't ask again or in Settings.
    public func quit() {
        if settings.askBeforeQuitting {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = String(localized: "Quit Egron?")
            alert.informativeText = Self.quitMessage(status: status, filterEnabled: filterEnabled, mode: mode, showAlerts: settings.showAlerts,
                                                       deniesWhenNoAppToAsk: settings.deniesWhenNoAppToAsk)
            alert.addButton(withTitle: String(localized: "Quit"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = String(localized: "Don’t ask again")
            let response = alert.runModal()
            guard response == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on { updateSettings { $0.askBeforeQuitting = false } }
        }
        NSApp.terminate(nil)
    }

    /// What stops while Egron is closed. The filter keeps applying rules and the mode with no app connected, except
    /// that a connection it would hold for an alert is allowed, or denied when the user chose that.
    nonisolated static func quitMessage(status: FilterStatus, filterEnabled: Bool, mode: OperatingMode, showAlerts: Bool,
                                        deniesWhenNoAppToAsk: Bool = false) -> String {
        guard status == .active, filterEnabled else {
            return String(localized: "Egron stops showing connections until it opens again.")
        }
        switch mode {
        case .alert where showAlerts && deniesWhenNoAppToAsk:
            return String(localized: "Rules keep applying, but connections that would show an alert are denied until Egron opens again.")
        case .alert where showAlerts:
            return String(localized: "Rules keep applying, but connections that would show an alert are allowed until Egron opens again.")
        case .silentDeny:
            return String(localized: "Rules and Silent Deny keep applying while Egron is closed.")
        case .alert, .silentAllow:
            return String(localized: "Rules keep applying while Egron is closed.")
        }
    }
}

extension NSApplication {
    /// Quits from async code. `terminate` waits for the quit task in `applicationShouldTerminate`, which cannot run on
    /// the main actor while the calling task is still on it, so Egron would hang. Starting from the run loop avoids that.
    public func terminateFromTask() {
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }
}
