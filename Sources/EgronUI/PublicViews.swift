import SwiftUI

/// Content of the menu bar extra window. Use with `.menuBarExtraStyle(.window)`.
public struct MenuBarContent: View {
    public init() {}
    public var body: some View { MenuBarPanel() }
}

public struct SettingsContent: View {
    public init() {}
    public var body: some View { SettingsScreen() }
}
