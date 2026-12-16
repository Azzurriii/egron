import SwiftUI

extension View {
    /// On macOS 27.0.x a narrow navigation split can loop while updating inspector
    /// constraints (#100, #106). Keep the resizable inspector inside the detail pane there.
    @ViewBuilder
    func screenInspector<Inspector: View>(
        isPresented: Binding<Bool>, idealWidth: CGFloat = 300, maxWidth: CGFloat = 420,
        @ViewBuilder content: () -> Inspector
    ) -> some View {
        let minWidth: CGFloat = 280
        let version = ProcessInfo.processInfo.operatingSystemVersion
        if version.majorVersion == 27 && version.minorVersion == 0 {
            HSplitView {
                self
                if isPresented.wrappedValue {
                    content().frame(minWidth: minWidth, idealWidth: idealWidth, maxWidth: maxWidth)
                }
            }
        } else {
            inspector(isPresented: isPresented) {
                content().inspectorColumnWidth(min: minWidth, ideal: idealWidth, max: maxWidth)
            }
        }
    }
}
