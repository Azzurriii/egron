import SwiftUI

/// Title and optional subtitle as plain text (no card). Use it through `ScreenTitleItem`, never in a toolbar directly.
public struct ScreenTitle: View {
    let title: String, subtitle: String?
    public init(_ title: String, subtitle: String? = nil) { self.title = title; self.subtitle = subtitle }
    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.egScreenTitle).lineLimit(1)
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).tabularNumbers().lineLimit(1) }
        }
        .frame(maxWidth: 420, alignment: .leading)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The one way a screen puts its title in the toolbar (the window title is hidden):
///
///     .toolbar { ScreenTitleItem("Rules", subtitle: "14 rules"); ... }
///
/// On macOS 26 every custom toolbar item gets a Liquid Glass capsule. The title is text, not a control, so the
/// shared background is turned off here, in one place, and no screen can drift from it.
public struct ScreenTitleItem<Content: View>: ToolbarContent {
    let content: Content

    /// A title view of your own (for example one that reads the model so the screen does not re-render with it).
    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) { content }
            .sharedBackgroundVisibility(.hidden)
    }
}

public extension ScreenTitleItem where Content == ScreenTitle {
    init(_ title: String, subtitle: String? = nil) { self.init { ScreenTitle(title, subtitle: subtitle) } }
}

/// A toolbar item for a view that is not a control (a progress indicator, a status label): no glass capsule.
public struct ToolbarStatusItem<Content: View>: ToolbarContent {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) { content }
            .sharedBackgroundVisibility(.hidden)
    }
}

public extension View {
    /// Reports this view's width, so a table can drop its low-priority columns when there is no room for them
    /// (narrow window, open inspector) instead of clipping the last column.
    func onWidthChange(_ action: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.width } action: { action($0) }
    }
}
