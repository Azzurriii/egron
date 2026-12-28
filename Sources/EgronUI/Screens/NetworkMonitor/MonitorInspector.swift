import SwiftUI
import AppKit
import EgronCore

struct MonitorInspector: View {
    @Environment(AppModel.self) private var model
    let vm: MonitorViewModel

    var body: some View {
        // The split view owns the column size. A selection must not change
        // the minimum size reported by the inspector during a constraint pass.
        content.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    }

    @ViewBuilder private var content: some View {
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
                        KeyValueRow("Network", c.endpoint.localizedNetwork, mono: false)
                        KeyValueRow("Port", PortServices.display(c.endpoint.port))
                        KeyValueRow("Protocol", c.endpoint.transport.title)
                        KeyValueRow("Direction", c.direction.localizedTitle)
                        KeyValueRow("Interface", c.interface.localizedName)
                        KeyValueRow("State", c.localizedState(now: vm.now))
                        KeyValueRow("Opened", String(localized: "\(c.connectionCount) times", comment: "How many times a connection was opened."))
                    }
                }
                TrafficCard(received: c.bytesReceived, sent: c.bytesSent)
                ProcessCard(app: c.app, pid: c.pid)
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
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Picker("Decision for this server", selection: Binding(
                get: { c.isDenied ? RuleAction.deny : RuleAction.allow },
                set: { model.setDecision($0, for: c) })) {
                Text("Allow").tag(RuleAction.allow)
                Text("Deny").tag(RuleAction.deny)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            SecondaryActions {
                Button("New Rule…", systemImage: "plus") { model.presentNewRuleEditor(for: c) }
                Button("Show Related", systemImage: "magnifyingglass") { model.showInMonitor(c) }
            }
        }
    }

    private func remote(_ c: Connection) -> String {
        guard model.settings.showLocations, let geo = c.endpoint.geo else { return c.endpoint.ip }
        return "\(c.endpoint.ip) (\(geo.localizedPlaceName))"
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
                        Text(([String(localized: "\(group.childCount) servers")] + (model.settings.showLocations ? [group.location] : [])).commaJoined)
                            .font(.caption).foregroundStyle(.secondary).tabularNumbers()
                    }
                }
                if let app = group.app {
                    VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                        ControlGroup {
                            Button("Allow All…") { vm.appDecision = AppDecisionRequest(app: app, action: .allow) }
                            Button("Deny All…") { vm.appDecision = AppDecisionRequest(app: app, action: .deny) }
                        }
                        .help("Allow or deny every connection of \(app.name) with one rule")
                        SecondaryActions {
                            Button("New Rule…", systemImage: "plus") { model.presentNewRuleEditor(forApp: app) }
                            Button("Show Related", systemImage: "magnifyingglass") { model.searchText = group.title }
                        }
                    }
                } else if group.countryCode != "??" {
                    SecondaryActions {
                        Button("Show Related", systemImage: "magnifyingglass") { model.searchText = group.title }
                    }
                }
                SectionCard("Summary") {
                    VStack(spacing: Theme.Spacing.s) {
                        HStack {
                            Text("Rule").foregroundStyle(.secondary)
                            Spacer()
                            RuleBadge(group.verdict, showsLabel: true)
                        }
                        .font(.callout)
                        KeyValueRow("Servers", Formatting.count(group.childCount))
                        KeyValueRow("Last activity", TimeText.since(group.isLive ? .now : group.lastSeen))
                    }
                }
                TrafficCard(received: group.received, sent: group.sent)
                if let app = group.app { ProcessCard(app: app, pid: nil) }
            }
            .padding(Theme.Spacing.l)
        }
    }

    private var kind: String {
        switch group.grouping { 
        case .apps: String(localized: "Application")
        case .domains: String(localized: "Domain")
        case .countries: String(localized: "Country")
        }
    }

    @ViewBuilder private var icon: some View {
        switch group.grouping {
        case .apps:
            if let app = group.app { AppIconTile(app: app, size: 40) }
        case .domains:
            Image(systemName: "network").font(.title2).foregroundStyle(.secondary).frame(width: 40, height: 40)
        case .countries:
            if let code = group.countryCode, CountryFlagImage.exists(code, in: model) {
                CountryFlagImage(code: code, width: 40).frame(width: 40, height: 40)
            } else {
                Image(systemName: "globe").font(.title2).foregroundStyle(.secondary).frame(width: 40, height: 40)
            }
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

    private func bar(_ title: LocalizedStringKey, bytes: UInt64, peak: Double, tint: Color) -> some View {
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
                    Text(app.signing.localizedSummary).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if let helper = app.helperName { KeyValueRow("Helper", helper) }
                if let pid { KeyValueRow("Process ID", String(pid)) }
            }
        })
    }
}
