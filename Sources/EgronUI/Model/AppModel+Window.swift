import SwiftUI
import AppKit

// MARK: - Opening the main window from the menu bar and from alerts

extension AppModel {
    /// The scene id of the main window. The app's `WindowGroup(id:)` must use it.
    public static let mainWindowID = "main"

    /// Makes `windowOpener` bring the main window to the front, creating it with `openWindow` when it was closed.
    /// `MenuBarLabel` and `MenuBarContent` call this from their own `openWindow` environment, so the opener exists
    /// without the main window ever having appeared.
    public func installWindowOpener(_ openWindow: OpenWindowAction) {
        installWindowOpener { openWindow(id: $0) }
    }

    /// Same, with a closure that opens the scene with the given id (for the app delegate or any code that has
    /// access to an `openWindow` action).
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
    }
}

/// The menu bar icon plus the installation of the model's window opener. Use it as the label of the app's
/// `MenuBarExtra`: that label exists from launch, whether or not the main window is open.
public struct MenuBarLabel: View {
    private let model: AppModel
    @Environment(\.openWindow) private var openWindow

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        MenuBarIcon()
            .task { model.installWindowOpener(openWindow) }
    }
}

/// A "Show Egron" item in the Window menu that opens (or fronts) the main window, and the installation of the
/// model's window opener. Menu commands exist from launch, so the opener is available even when the menu bar icon
/// is hidden and the main window was never shown. Add it to the main scene: `.commands { WindowCommands(model: model) }`.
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
