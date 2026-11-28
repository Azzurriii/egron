import SwiftUI

// Screen titles are the native window title and subtitle: every screen sets `.navigationTitle` and
// `.navigationSubtitle`, and the window uses the unified toolbar style, which places them after the sidebar
// toggle with the system's own spacing. Do not put a title view in a toolbar item.

/// A toolbar item for a view that is not a control (a progress indicator, a status label): no glass capsule.
public struct ToolbarStatusItem<Content: View>: ToolbarContent {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: .primaryAction) { content }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) { content }
        }
    }
}

public extension View {
    /// Reports this view's width, so a table can drop its low-priority columns when there is no room for them
    /// (narrow window, open inspector) instead of clipping the last column.
    func onWidthChange(_ action: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.width } action: { action($0) }
    }
}
