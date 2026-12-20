import SwiftUI
import EgronCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("sidebarRuleGroupsExpanded") private var ruleGroupsExpanded = true

    var body: some View {
        List(selection: Binding<SidebarItem?>(get: { model.sidebarItem }, set: { if let item = $0 { model.select(item) } })) {
            Section("Monitor") {
                row(.networkMonitor, badge: model.connectionCount)
                row(.traffic)
                row(.map)
                row(.trackers)
            }
            Section("Firewall") {
                if model.groups.isEmpty {
                    rulesRow
                } else {
                    DisclosureGroup(isExpanded: $ruleGroupsExpanded) {
                        RuleGroupRows()
                    } label: {
                        rulesRow
                    }
                }
                row(.applications)
                row(.profiles)
                row(.blocklists)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { SidebarFooter() }
    }

    private var rulesRow: some View {
        Label(Route.rules.title, systemImage: Route.rules.symbolName)
            .badge(model.ruleCount)
            .contextMenu {
                Button("New Rule Group…", systemImage: "folder.badge.plus") { model.ruleGroupPrompt = .new }
            }
            .tag(SidebarItem.route(.rules))
    }

    /// One sidebar row. The tag must be the outermost modifier: inside `.badge` or a conditional the list
    /// does not see it and the row cannot be selected. A badge of 0 draws nothing.
    private func row(_ route: Route, badge: Int = 0) -> some View {
        Label(route.title, systemImage: route.symbolName)
            .badge(badge)
            .tag(SidebarItem.route(route))
    }
}

struct SidebarFooter: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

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

            LockdownToggle()
                .padding(.horizontal, Theme.Spacing.m)

            Button { openSettings() } label: {
                Label("Settings", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Theme.Spacing.m).padding(.vertical, 6)
        }
        .padding(Theme.Spacing.m)
    }
}

struct LockdownToggle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Toggle(isOn: Binding(get: { model.lockdown }, set: { model.setLockdown($0) })) {
            Label("Lockdown", systemImage: model.lockdown ? "lock.fill" : "lock.open")
        }
        .toggleStyle(.switch)
        .disabled(!model.lockdown && !(model.status.isFiltering && model.filterEnabled))
        .help(model.lockdown ? "End Lockdown and resume normal filtering" : "Block network connections except loopback and macOS DHCP")
    }
}

#Preview("Sidebar") {
    SidebarView().environment(AppModel.preview).frame(width: 240, height: 600)
}
