import SwiftUI
import AppKit

struct DatabaseUnavailable: View {
    let error: ModelError

    var body: some View {
        ContentUnavailableView {
            Label { Text(verbatim: error.title) } icon: { Image(systemName: "exclamationmark.triangle") }
        } description: {
            Text(verbatim: error.message)
        }
    }
}

/// Content of the menu bar extra window. Use with `.menuBarExtraStyle(.window)`.
public struct MenuBarContent: View {
    public init() {}
    @Environment(AppModel.self) private var model

    public var body: some View {
        if let error = model.databaseError {
            VStack {
                DatabaseUnavailable(error: error)
                Button("Quit Egron") { model.quit() }
            }
            .padding(MenuBarMetrics.padding)
            .frame(width: MenuBarMetrics.width, height: MenuBarMetrics.height)
        } else if model.isLoaded {
            MenuBarPanel()
        } else {
            ProgressView().frame(width: MenuBarMetrics.width, height: MenuBarMetrics.height)
        }
    }
}

public struct SettingsContent: View {
    @Environment(AppModel.self) private var model
    @State private var isOpen = true

    public init() {}
    public var body: some View {
        // SwiftUI retains the Settings window after close. Keep only the window hook alive.
        ZStack {
            if let error = model.databaseError { DatabaseUnavailable(error: error) }
            else if isOpen && model.isLoaded { SettingsScreen() }
        }
        .frame(minWidth: 560, idealWidth: 640, maxWidth: .infinity, minHeight: 420, idealHeight: 640, maxHeight: .infinity)
        .background(ResizableWindow(isOpen: $isOpen))
    }
}

/// SwiftUI leaves a Settings scene's window without a resize handle whatever its resizability; this adds one.
/// The content's min frame still bounds the size.
private struct ResizableWindow: NSViewRepresentable {
    @Binding var isOpen: Bool

    final class Probe: NSView {
        var isOpen: Binding<Bool>?

        @objc private func opened(_ notification: Notification) { isOpen?.wrappedValue = true }
        @objc private func closed(_ notification: Notification) { isOpen?.wrappedValue = false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            guard let window else { return }
            window.styleMask.insert(.resizable)
            center.addObserver(self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: window)
            center.addObserver(self, selector: #selector(opened), name: NSWindow.didBecomeKeyNotification, object: window)
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ nsView: Probe, context: Context) { nsView.isOpen = $isOpen }
}
