import SwiftUI
import AppKit

/// Reports whether the view lives in the app's `Settings` scene window (⌘,) rather than in the main window, so the
/// screen can skip its toolbar title there (the Settings window already titles itself).
struct SettingsWindowProbe: NSViewRepresentable {
    @Binding var isSettingsScene: Bool

    final class ProbeView: NSView {
        var onChange: ((Bool) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let id = window?.identifier?.rawValue ?? ""
            onChange?(id.localizedCaseInsensitiveContains("settings"))
        }
    }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onChange = { value in isSettingsScene = value }
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {}
}
