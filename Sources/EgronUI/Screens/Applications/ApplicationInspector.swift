import SwiftUI
import EgronCore

/// Inspector for the selected application: identity, traffic, its rules, application groups and recent connections.
struct ApplicationInspector: View {
    @Environment(AppModel.self) private var model
    let app: ApplicationSummary?
    @Binding var decision: AppDecisionRequest?
    @Binding var showGroups: Bool

    var body: some View {
        Group {
            if let summary = app {
                content(summary)
            } else {
                EmptyState("No Application Selected", systemImage: "square.grid.2x2",
                           message: "Select an application to see its identity, rules and recent connections.")
            }
        }
    }

    // MARK: Content

    private func content(_ summary: ApplicationSummary) -> some View {
        let app = summary.app
        let rules = model.rules(for: app).sorted { $0.createdAt < $1.createdAt }
        let recent = model.connections.filter { $0.app.id == app.id }

        return ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                header(app, isLive: summary.isLive)
                identity(app)
                traffic(summary)
                rulesCard(app, rules: rules)
                groupsCard(app)
                connectionsCard(app, recent: recent)
            }
            .padding(Theme.Spacing.l)
        }
    }

    private func header(_ app: AppIdentity, isLive: Bool) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            AppIconTile(app: app, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Spacing.xs) {
                    Text(app.name).font(.title3.weight(.semibold)).lineLimit(2)
                    if isLive { LiveDot(size: 7) }
                }
                SigningLabel(signing: app.signing).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Identity

    private func identity(_ app: AppIdentity) -> some View {
        SectionCard("Identity") {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                if let bundleID = app.bundleID {
                    KeyValueRow("Bundle ID") { Text(bundleID).font(.egMonoSmall).textSelection(.enabled) }
                }
                if let helper = app.helperName {
                    KeyValueRow("Helper", helper)
                }
                if let team = app.signing.teamID {
                    KeyValueRow("Team ID") { Text(team).font(.egMonoSmall).textSelection(.enabled) }
                }
                KeyValueRow("Signing", app.signing.summary)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Path").font(.callout).foregroundStyle(.secondary)
                    Text(app.path).font(.egMonoSmall).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                Button("Reveal in Finder", systemImage: "folder") { FinderReveal.reveal(path: app.path) }
                    .disabled(!FileManager.default.fileExists(atPath: app.path))
                    .controlSize(.small)
            }
        }
    }

    // MARK: Traffic

    private func traffic(_ s: ApplicationSummary) -> some View {
        SectionCard("Traffic") {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                KeyValueRow("Sent") { Text(Formatting.bytes(s.bytesSent)).foregroundStyle(Theme.outgoing) }
                KeyValueRow("Received") { Text(Formatting.bytes(s.bytesReceived)).foregroundStyle(Theme.incoming) }
                KeyValueRow("Connections allowed", Formatting.count(s.allowedCount))
                KeyValueRow("Connections denied", Formatting.count(s.deniedCount))
                KeyValueRow("Last activity", s.lastSeen.map { Formatting.relativeTime(from: $0) }.map { $0 == "now" ? $0 : "\($0) ago" } ?? "Never")
            }
        }
    }

    // MARK: Rules

    private func rulesCard(_ app: AppIdentity, rules: [Rule]) -> some View {
        SectionCard("Rules") {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                if rules.isEmpty {
                    Text("No rules apply specifically to \(app.name). Connections follow your other rules and the operating mode.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: Theme.Spacing.s) {
                        ForEach(rules) { rule in ruleRow(rule) }
                    }
                }
                HStack(spacing: Theme.Spacing.s) {
                    Button("New Rule for this App…", systemImage: "plus") { model.presentNewRuleEditor(forApp: app) }
                    Spacer(minLength: 0)
                }
                .controlSize(.small)
                HStack(spacing: Theme.Spacing.s) {
                    Button("Allow All…", systemImage: "checkmark.circle") { decision = AppDecisionRequest(app: app, action: .allow) }
                    Button("Deny All…", systemImage: "minus.circle") { decision = AppDecisionRequest(app: app, action: .deny) }
                }
                .controlSize(.small)
            }
        }
    }

    private func ruleRow(_ rule: Rule) -> some View {
        let group = model.group(id: rule.groupID)
        return HStack(alignment: .center, spacing: Theme.Spacing.s) {
            Toggle("Enable rule", isOn: Binding(get: { rule.isEnabled }, set: { model.setRuleEnabled(rule.id, $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.ruleTitle(rule)).font(.callout).lineLimit(2).foregroundStyle(rule.isEnabled ? .primary : .secondary)
                Text(ruleCaption(rule, group: group)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            RuleBadge(action: rule.action)
            Button { model.presentRuleEditor(editing: rule) } label: { Image(systemName: "pencil") }
                .buttonStyle(.borderless)
                .help("Edit Rule")
                .accessibilityLabel("Edit rule")
        }
    }

    private func ruleCaption(_ rule: Rule, group: RuleGroup?) -> String {
        var parts: [String] = []
        if let g = group { parts.append(g.isEnabled ? g.name : "\(g.name) (off)") }
        parts.append(rule.lifetime.title)
        parts.append("\(Formatting.count(rule.matchCount)) \(rule.matchCount == 1 ? "match" : "matches")")
        return parts.joined(separator: ", ")
    }

    // MARK: Groups

    private func groupsCard(_ app: AppIdentity) -> some View {
        SectionCard("Application Groups", accessory: {
            Button("Manage…") { showGroups = true }.controlSize(.small)
        }) {
            if model.appGroups.isEmpty {
                Text("Groups let one rule cover several applications. You have not created any yet.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    ForEach(model.appGroups) { group in
                        Toggle(group.name, isOn: membership(of: app, in: group)).toggleStyle(.checkbox)
                    }
                }
            }
        }
    }

    private func membership(of app: AppIdentity, in group: AppGroup) -> Binding<Bool> {
        Binding(
            get: { model.appGroups.first { $0.id == group.id }?.contains(app) ?? false },
            set: { member in
                guard var g = model.appGroups.first(where: { $0.id == group.id }) else { return }
                if member { if !g.contains(app) { g.members.append(app.ref()) } } else { g.members.removeAll { $0.matches(app) } }
                model.updateAppGroup(g)
            })
    }

    // MARK: Recent connections

    private func connectionsCard(_ app: AppIdentity, recent: [Connection]) -> some View {
        SectionCard("Recent Connections") {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                if recent.isEmpty {
                    Text("No connections recorded.").font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(recent.prefix(6)) { c in
                        Button { model.showInMonitor(c) } label: {
                            HStack(spacing: Theme.Spacing.s) {
                                RuleBadge(c.isDenied ? .denied : .allowed, size: 13)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(c.endpoint.displayHost).font(.egMonoSmall).lineLimit(1).truncationMode(.middle)
                                    Text("\(c.endpoint.transport.title), port \(PortServices.display(c.endpoint.port))")
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Text(Formatting.relativeTime(from: c.lastSeen)).font(.caption).foregroundStyle(.secondary).tabularNumbers()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Show in Network Monitor")
                    }
                }
                Button("Show All in Network Monitor", systemImage: "waveform.path.ecg") {
                    model.navigate(to: .networkMonitor, search: app.name)
                }
                .controlSize(.small)
                .disabled(recent.isEmpty)
            }
        }
    }
}
