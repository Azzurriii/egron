import SwiftUI
import AppKit
import EgronCore

/// Inspector content: the selected server, the selected group, or an empty state.
struct MonitorInspector: View {
    @Environment(AppModel.self) private var model
    let vm: MonitorViewModel

    var body: some View {
        // A server that is on screen comes from the rows (so the inspector follows their updates); one that is
        // filtered out or out of range is read from the model.
        if let id = model.selectedConnectionID, let c = vm.rowsByID[id]?.connection ?? model.connection(id: id) {
            ConnectionInspector(vm: vm, connection: c)
        } else if let id = vm.selectedGroupID, let g = vm.rowsByID[id], g.isGroup {
            GroupInspector(vm: vm, group: g)
        } else {
            ContentUnavailableView("No Selection", systemImage: "sidebar.trailing",
                                   description: Text("Select a server to see its rule, traffic and process."))
        }
    }
}

// MARK: - Server

private struct ConnectionInspector: View {
    @Environment(AppModel.self) private var model
    let vm: MonitorViewModel
    let connection: Connection

    var body: some View {
        let c = connection
        let matched = model.matchedRule(for: c)
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                header(c)
                actions(c)
                SectionCard("Matched rule") {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                        Text(matched.title).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                        Text(matched.meta).font(.caption).foregroundStyle(.secondary).tabularNumbers()
                        if matched.ruleID != nil || matched.blocklistID != nil {
                            Button(matched.ruleID != nil ? "Show Rule" : "Show Blocklist") { showMatch(matched) }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                }
                SectionCard("Connection") {
                    VStack(spacing: Theme.Spacing.s) {
                        KeyValueRow("Remote", remote(c), mono: false)
                        KeyValueRow("Port", PortServices.display(c.endpoint.port))
                        KeyValueRow("Protocol", c.endpoint.transport.title)
                        KeyValueRow("Direction", c.direction.title)
                        KeyValueRow("Interface", c.interface.displayName)
                        KeyValueRow("State", c.stateDescription(now: vm.now))
                        KeyValueRow("Opened", "\(Formatting.count(c.connectionCount)) \(c.connectionCount == 1 ? "time" : "times")")
                    }
                }
                TrafficCard(received: c.bytesReceived, sent: c.bytesSent)
                ProcessCard(app: c.app, pid: c.pid)
                if model.settings.showLocations { LocationFootnote() }
            }
            .padding(Theme.Spacing.l)
        }
    }

    private func header(_ c: Connection) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            AppIconTile(app: c.app, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.app.name).font(.caption).foregroundStyle(.secondary)
                Text(c.endpoint.displayHost).font(.headline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if c.endpoint.host != nil { Text(c.endpoint.ip).font(.caption).foregroundStyle(.secondary).tabularNumbers().textSelection(.enabled) }
            }
        }
    }

    private func actions(_ c: Connection) -> some View {
        VStack(spacing: Theme.Spacing.s) {
            Picker("Decision for this server", selection: Binding(
                get: { c.isDenied ? RuleAction.deny : RuleAction.allow },
                set: { model.setDecision($0, for: c) })) {
                Text("Allow").tag(RuleAction.allow)
                Text("Deny").tag(RuleAction.deny)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            HStack(spacing: Theme.Spacing.s) {
                Button("Create Rule…") { model.presentNewRuleEditor(for: c) }.frame(maxWidth: .infinity)
                Button("Show Related") { model.showInMonitor(c) }.frame(maxWidth: .infinity)
            }
            .controlSize(.regular)
        }
    }

    private func remote(_ c: Connection) -> String {
        guard model.settings.showLocations, let geo = c.endpoint.geo else { return c.endpoint.ip }
        return "\(c.endpoint.ip) (\(geo.isLocal ? "Local network" : geo.shortName))"
    }

    private func showMatch(_ m: MatchedRuleInfo) {
        if let id = m.ruleID { model.selectedRuleID = id; model.navigate(to: .rules) }
        else if let id = m.blocklistID { model.selectedBlocklistID = id; model.navigate(to: .blocklists) }
    }
}

// MARK: - Group

private struct GroupInspector: View {
    @Environment(AppModel.self) private var model
    let vm: MonitorViewModel
    let group: MonitorRow

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                HStack(alignment: .top, spacing: Theme.Spacing.m) {
                    icon
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind).font(.caption).foregroundStyle(.secondary)
                        Text(group.title).font(.headline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        Text("\(group.childCount) \(group.childCount == 1 ? "server" : "servers")" + (model.settings.showLocations ? ", \(group.location)" : ""))
                            .font(.caption).foregroundStyle(.secondary).tabularNumbers()
                    }
                }
                if let app = group.app {
                    // The same app-wide rule the Applications screen makes, asked for with the same confirmation.
                    HStack(spacing: Theme.Spacing.s) {
                        Button("Allow All…") { vm.appDecision = AppDecisionRequest(app: app, action: .allow) }.frame(maxWidth: .infinity)
                        Button("Deny All…") { vm.appDecision = AppDecisionRequest(app: app, action: .deny) }.frame(maxWidth: .infinity)
                    }
                    .help("Allow or deny every connection of \(app.name) with one rule")
                    HStack(spacing: Theme.Spacing.s) {
                        Button("New Rule…") { model.presentNewRuleEditor(forApp: app) }.frame(maxWidth: .infinity)
                        Button("Show Related") { model.searchText = group.title }.frame(maxWidth: .infinity)
                    }
                } else if group.countryCode != "??" {
                    Button("Show Related") { model.searchText = group.title }.frame(maxWidth: .infinity)
                }
                SectionCard("Summary") {
                    VStack(spacing: Theme.Spacing.s) {
                        HStack {
                            Text("Rule").foregroundStyle(.secondary)
                            Spacer()
                            RuleBadge(group.verdict, showsLabel: true)
                        }
                        .font(.callout)
                        KeyValueRow("Servers", "\(group.childCount)")
                        KeyValueRow("Last activity", group.isLive ? "now" : Formatting.relativeTime(from: group.lastSeen))
                    }
                }
                TrafficCard(received: group.received, sent: group.sent)
                if let app = group.app { ProcessCard(app: app, pid: nil) }
                if model.settings.showLocations { LocationFootnote() }
            }
            .padding(Theme.Spacing.l)
        }
    }

    private var kind: String {
        switch group.grouping { case .apps: "Application"; case .domains: "Domain"; case .countries: "Country" }
    }

    @ViewBuilder private var icon: some View {
        switch group.grouping {
        case .apps:
            if let app = group.app { AppIconTile(app: app, size: 40) }
        case .domains:
            Image(systemName: "network").font(.title2).foregroundStyle(.secondary).frame(width: 40, height: 40)
        case .countries:
            Image(systemName: "globe").font(.title2).foregroundStyle(.secondary).frame(width: 40, height: 40)
        }
    }
}

// MARK: - Shared cards

private struct TrafficCard: View {
    let received: UInt64, sent: UInt64

    var body: some View {
        let peak = Double(max(received, sent, 1))
        SectionCard("Traffic") {
            VStack(spacing: Theme.Spacing.m) {
                bar("Received", bytes: received, peak: peak, tint: Theme.incoming)
                bar("Sent", bytes: sent, peak: peak, tint: Theme.outgoing)
            }
        }
    }

    private func bar(_ title: String, bytes: UInt64, peak: Double, tint: Color) -> some View {
        VStack(spacing: Theme.Spacing.xs) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                Text(Formatting.bytes(bytes)).fontWeight(.semibold).tabularNumbers()
            }
            .font(.callout)
            ProgressView(value: Double(bytes), total: peak).tint(tint).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ProcessCard: View {
    let app: AppIdentity
    let pid: Int32?

    var body: some View {
        SectionCard("Process", accessory: {
            if !app.path.isEmpty {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.path)]) } label: {
                    Image(systemName: "magnifyingglass.circle")
                }
                .buttonStyle(.borderless)
                .help("Reveal in Finder")
                .accessibilityLabel("Reveal in Finder")
            }
        }, content: {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text(app.path).font(.egMonoSmall).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                    Image(systemName: app.signing.isVerified ? "checkmark.shield.fill" : "exclamationmark.shield")
                        .foregroundStyle(app.signing.isVerified ? Theme.allowed : Theme.attention)
                        .accessibilityHidden(true)
                    Text(app.signing.summary).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if let helper = app.helperName { KeyValueRow("Helper", helper) }
                if let pid { KeyValueRow("Process ID", "\(pid)") }
            }
        })
    }
}

private struct LocationFootnote: View {
    var body: some View {
        Text("Location is approximate, from the local GeoIP database. No addresses leave this Mac.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
