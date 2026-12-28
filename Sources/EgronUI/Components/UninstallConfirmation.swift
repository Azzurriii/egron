import AppKit

/// Removes Egron from this Mac: its filter extension, network settings, login item and data, then the app itself.
/// The app target provides it; `AppModel.uninstaller` is nil where it is not set, and no Uninstall command shows.
public protocol AppUninstaller: AnyObject {
    /// Runs every step and quits, or reports a failure and leaves Egron installed.
    /// - Parameter keepingData: Leaves the rules, history and preferences for a later reinstall.
    func uninstall(keepingData: Bool) async
}

extension AppModel {
    /// Asks to uninstall Egron, then does it. The Egron menu and Settings › General come here.
    public func uninstall() {
        guard let uninstaller else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Uninstall Egron?")
        alert.informativeText = String(localized: """
            Egron removes its filter extension and login item, then moves itself to the Trash. \
            Your rules and history go to the Trash too unless you keep them. Your Pro license stays in your Keychain. \
            macOS may finish removing the extension only after you restart your Mac.
            """)
        alert.addButton(withTitle: String(localized: "Uninstall")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        let keep = NSButton(checkboxWithTitle: String(localized: "Keep rules and history"), target: nil, action: nil)
        alert.accessoryView = keep
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let keepingData = keep.state == .on
        Task { await uninstaller.uninstall(keepingData: keepingData) }
    }
}
