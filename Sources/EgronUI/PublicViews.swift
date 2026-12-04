import SwiftUI
import AppKit

/// Content of the menu bar extra window. Use with `.menuBarExtraStyle(.window)`.
public struct MenuBarContent: View {
    public init() {}
    public var body: some View { MenuBarPanel() }
}

public struct SettingsContent: View {
    public init() {}
    public var body: some View {
        SettingsScreen()
            .frame(minWidth: 560, idealWidth: 640, maxWidth: .infinity, minHeight: 420, idealHeight: 640, maxHeight: .infinity)
            .background(ResizableWindow())
    }
}

/// SwiftUI leaves a Settings scene's window without a resize handle whatever its resizability; this adds one.
/// The content's min frame still bounds the size.
private struct ResizableWindow: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.styleMask.insert(.resizable)
        }
    }

    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
