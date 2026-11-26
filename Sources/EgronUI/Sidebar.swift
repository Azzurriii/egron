import SwiftUI
import EgronCore

/// Native sidebar: Monitor and Firewall sections, status card and Settings at the bottom.
struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(selection: Binding<Route?>(get: { model.route == .settings ? nil : model.route }, set: { if let r = $0 { model.select(r) } })) {
            Section("Monitor") {
                row(.networkMonitor, badge: model.connectionCount)
                row(.traffic)
                row(.map)
            }
            Section("Firewall") {
                row(.rules, badge: model.ruleCount)
                row(.applications)
                row(.profiles)
                row(.blocklists)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { SidebarFooter() }
    }

    /// One sidebar row. The tag must be the outermost modifier: a tag placed inside `.badge` (or inside a
    /// conditional) is not seen by the list, and the row then cannot be selected. A badge of 0 draws nothing.
    private func row(_ route: Route, badge: Int = 0) -> some View {
        Label(route.title, systemImage: route.symbolName)
            .badge(badge)
            .tag(route)
    }
}

/// Honest status card plus the Settings entry.
struct SidebarFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: Theme.Spacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                    LiveDot(isLive: model.status.isLive)
                    Text(model.statusText).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                }
                Text(model.statusSubtitle).font(.caption).foregroundStyle(.secondary).padding(.leading, 16)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Spacing.m)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline.opacity(0.5)))
            .accessibilityElement(children: .combine)

            Button { model.select(.settings) } label: {
                Label("Settings", systemImage: Route.settings.symbolName).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Theme.Spacing.m).padding(.vertical, 6)
            .background(model.route == .settings ? AnyShapeStyle(Color.accentColor.opacity(0.18)) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            .accessibilityLabel("Settings")
        }
        .padding(Theme.Spacing.m)
    }
}

#Preview("Sidebar") {
    SidebarView().environment(AppModel.preview).frame(width: 240, height: 600)
}
