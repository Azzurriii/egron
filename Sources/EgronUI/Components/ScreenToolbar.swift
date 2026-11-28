import SwiftUI

// Screens set `.navigationTitle` and `.navigationSubtitle`; the unified toolbar style places them after the
// sidebar toggle. Do not put a title view in a toolbar item.

/// A toolbar item for a view that is not a control, drawn without a glass capsule.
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
    /// Reports this view's width so a table can drop low-priority columns instead of clipping the last one.
    func onWidthChange(_ action: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.width } action: { action($0) }
    }
}
