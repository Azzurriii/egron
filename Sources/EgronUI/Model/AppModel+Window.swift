import SwiftUI
import AppKit

extension AppModel {
    /// The scene id of the main window. The app's `WindowGroup(id:)` must use it.
    public static let mainWindowID = "main"
    /// The scene id of the rule editor window. The app's `Window(id:)` must use it.
    public static let ruleEditorWindowID = "rule-editor"

    /// Makes `windowOpener` front the main window, or create it with `openWindow` if closed.
    public func installWindowOpener(_ openWindow: OpenWindowAction) {
        installWindowOpener { openWindow(id: $0) }
    }

    public func installWindowOpener(_ open: @escaping @MainActor (String) -> Void) {
        windowOpener = {
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { ($0.identifier?.rawValue ?? "").contains(Self.mainWindowID) && $0.canBecomeMain }) {
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.makeKeyAndOrderFront(nil)
            } else {
                open(Self.mainWindowID)
            }
        }
        ruleEditorOpener = {
            NSApp.activate(ignoringOtherApps: true)
            open(Self.ruleEditorWindowID)
        }
    }
}

/// The menu bar icon; also installs the model's window opener.
public struct MenuBarLabel: View {
    private let model: AppModel
    @Environment(\.openWindow) private var openWindow

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        MenuBarIcon()
            .task { model.installWindowOpener(openWindow) }
    }
}

/// A "Show Egron" Window menu item that also installs the opener, so it exists even when the menu bar icon is hidden.
public struct WindowCommands: Commands {
    private let model: AppModel
    @Environment(\.openWindow) private var openWindow

    public init(model: AppModel) { self.model = model }

    public var body: some Commands {
        let _ = installOpener()
        CommandGroup(after: .windowArrangement) {
            Button("Show Egron") { model.windowOpener?() }
        }
    }

    private func installOpener() {
        if model.windowOpener == nil { model.installWindowOpener(openWindow) }
    }
}
