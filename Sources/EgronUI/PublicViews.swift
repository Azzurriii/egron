import SwiftUI

// Stable public entry points for the app target; the screens behind them can change without touching this file.

/// Content of the menu bar extra window. Host in `MenuBarExtra(...) { MenuBarContent() }` with `.menuBarExtraStyle(.window)`.
public struct MenuBarContent: View {
    public init() {}
    public var body: some View { MenuBarPanel() }
}

/// Content of the app's `Settings` scene (⌘,).
public struct SettingsContent: View {
    public init() {}
    public var body: some View { SettingsScreen() }
}
