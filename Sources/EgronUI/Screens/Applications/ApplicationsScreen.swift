import SwiftUI
import EgronCore

/// Every application the firewall has seen: a sortable, searchable table with an inspector for the selected app
/// and a manager for application groups. Search text comes from the toolbar field (`model.searchText`).
struct ApplicationsScreen: View {
    @Environment(AppModel.self) private var model

    @State private var selection: String?
    @State private var filter: ApplicationFilter = .all
    @State private var sortOrder = [KeyPathComparator(\ApplicationRow.lastActivity, order: .reverse)]
    @State private var showInspector = true
    @State private var showGroups = false
    @State private var decision: AppDecisionRequest?
    /// Width of the table: Signing and Rules are dropped when there is no room (inspector open at the minimum window size).
    @State private var tableWidth: CGFloat = 10_000

    var body: some View {
        let all = model.applications()
        let visible = model.applications(applySearch: true)
        let rows = makeRows(from: visible).filter { filter.includes($0) }.sorted(using: sortOrder)
        let selected = all.first { $0.id == selection }
        let appsByID = Dictionary(all.map { ($0.id, $0.app) }, uniquingKeysWith: { first, _ in first })

        Group {
            if all.isEmpty {
                EmptyState("No Applications Yet", systemImage: "square.grid.2x2",
                           message: "Applications appear here the first time they use the network.")
            } else {
                table(rows, apps: appsByID)
                    .overlay {
                        if rows.isEmpty {
                            ContentUnavailableView {
                                Label("No Matching Applications", systemImage: "magnifyingglass")
                            } description: {
                                Text(model.searchText.isEmpty ? "No application matches the “\(filter.title)” filter." : "Nothing matches “\(model.searchText)”.")
                            } actions: {
                                if filter != .all { Button("Show All Applications") { filter = .all } }
                            }
                        }
                    }
            }
        }
        .navigationTitle(Route.applications.title)
        .toolbar {
            ScreenTitleItem(Route.applications.title, subtitle: subtitle(total: all.count, shown: rows.count))
            ToolbarItem(placement: .principal) {
                PillSegmented(selection: $filter, options: ApplicationFilter.allCases.map { ($0, $0.title) }, accessibilityLabel: "Filter applications")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { showGroups = true } label: { Label("Application Groups", systemImage: "square.stack.3d.up") }
                    .help("Create and edit application groups")
                Button { showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.trailing") }
                    .help(showInspector ? "Hide Inspector" : "Show Inspector")
            }
        }
        .inspector(isPresented: $showInspector) {
            ApplicationInspector(app: selected, decision: $decision, showGroups: $showGroups)
                .inspectorColumnWidth(min: 280, ideal: 300, max: 420)
        }
        .sheet(isPresented: $showGroups) { ApplicationGroupsSheet() }
        .confirmationDialog(decision.map { DecisionText.title($0) } ?? "", isPresented: decisionPresented,
                            titleVisibility: .visible, presenting: decision) { request in
            Button(DecisionText.button(request), role: request.action == .deny ? .destructive : nil) { apply(request) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(DecisionText.message(request, model: model))
        }
    }

    // MARK: Table

    private func table(_ rows: [ApplicationRow], apps: [String: AppIdentity]) -> some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Application", value: \.name) { row in
                HStack(spacing: Theme.Spacing.s) {
                    if let app = apps[row.id] { AppIconTile(app: app, size: 24) }
                    Text(row.name).lineLimit(1)
                    if row.isLive { LiveDot(size: 6) }
                }
            }
            .width(min: 150, ideal: 220)

            if tableWidth >= 710 {
                TableColumn("Signing", value: \.signingRank) { row in
                    SigningLabel(signing: row.signing).font(.callout)
                }
                .width(min: 100, ideal: 150)
            }

            if tableWidth >= 600 {
                TableColumn("Rules", value: \.ruleCount) { row in
                    Text(Formatting.count(row.ruleCount)).tabularNumbers().foregroundStyle(row.ruleCount == 0 ? .secondary : .primary)
                }
                .width(min: 40, ideal: 54)
                .alignment(.numeric)
            }

            TableColumn("Allowed", value: \.allowed) { row in
                Text(Formatting.count(row.allowed)).tabularNumbers().foregroundStyle(row.allowed == 0 ? .secondary : Theme.allowed)
            }
            .width(min: 52, ideal: 72)
            .alignment(.numeric)

            TableColumn("Denied", value: \.denied) { row in
                Text(Formatting.count(row.denied)).tabularNumbers().foregroundStyle(row.denied == 0 ? .secondary : Theme.denied)
            }
            .width(min: 52, ideal: 72)
            .alignment(.numeric)

            TableColumn("Sent", value: \.sent) { row in
                Text(Formatting.bytes(row.sent)).tabularNumbers().foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 84)
            .alignment(.numeric)

            TableColumn("Received", value: \.received) { row in
                Text(Formatting.bytes(row.received)).tabularNumbers().foregroundStyle(.secondary)
            }
            .width(min: 64, ideal: 84)
            .alignment(.numeric)

            TableColumn("Last Activity", value: \.lastActivity) { row in
                Text(row.hasActivity ? Formatting.relativeTime(from: row.lastActivity) : "Never").tabularNumbers().foregroundStyle(.secondary)
            }
            .width(min: 92, ideal: 100)
            .alignment(.numeric)
        }
        .onWidthChange { tableWidth = $0 }
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let app = apps[id] {
                Button("Allow All Connections…", systemImage: "checkmark.circle") { decision = AppDecisionRequest(app: app, action: .allow) }
                Button("Deny All Connections…", systemImage: "minus.circle") { decision = AppDecisionRequest(app: app, action: .deny) }
                Divider()
                Button("New Rule for This App…", systemImage: "plus") { newRule(for: app) }
                Button("Show Connections in Network Monitor", systemImage: "waveform.path.ecg") {
                    model.navigate(to: .networkMonitor, search: app.name)
                }
                Button("Reveal in Finder", systemImage: "folder") { FinderReveal.reveal(path: app.path) }
                    .disabled(!FileManager.default.fileExists(atPath: app.path))
            }
        } primaryAction: { ids in
            if ids.first != nil { showInspector = true }
        }
    }

    // MARK: Data

    private func makeRows(from summaries: [ApplicationSummary]) -> [ApplicationRow] {
        summaries.map { s in
            ApplicationRow(id: s.id, name: s.app.name, signing: s.app.signing, signingRank: s.app.signing.rank,
                           ruleCount: s.ruleCount, allowed: s.allowedCount, denied: s.deniedCount,
                           sent: s.bytesSent, received: s.bytesReceived,
                           lastActivity: s.lastSeen ?? .distantPast, hasActivity: s.lastSeen != nil, isLive: s.isLive)
        }
    }

    private func subtitle(total: Int, shown: Int) -> String {
        let noun = total == 1 ? "application" : "applications"
        return shown == total ? "\(total) \(noun)" : "\(shown) of \(total) \(noun)"
    }

    // MARK: Actions

    private var decisionPresented: Binding<Bool> {
        Binding(get: { decision != nil }, set: { if !$0 { decision = nil } })
    }

    private func newRule(for app: AppIdentity) { model.presentNewRuleEditor(forApp: app) }

    /// Creates (or updates) the app-wide rule behind "Allow all" / "Deny all".
    private func apply(_ request: AppDecisionRequest) { model.setAppWideDecision(request.action, for: request.app) }
}

// MARK: - "Allow all / Deny all" confirmation

struct AppDecisionRequest: Identifiable, Hashable {
    var id = UUID()
    var app: AppIdentity
    var action: RuleAction
}

enum DecisionText {
    static func title(_ r: AppDecisionRequest) -> String {
        r.action == .deny ? "Deny all connections from \(r.app.name)?" : "Allow all connections from \(r.app.name)?"
    }
    static func button(_ r: AppDecisionRequest) -> String { r.action == .deny ? "Deny \(r.app.name)" : "Allow \(r.app.name)" }

    @MainActor static func message(_ r: AppDecisionRequest, model: AppModel) -> String {
        let cond = model.appWideCondition(for: r.app, action: r.action)
        let preview = Rule(action: r.action, condition: cond, groupID: model.defaultGroup?.id ?? UUID())
        let existing = model.appWideRule(for: r.app, action: r.action)
        let what = r.action == .deny
            ? "outgoing and incoming connections"
            : "outgoing connections (incoming connections still follow your profile)"
        var text = existing == nil
            ? "This adds the rule “\(preview.title())” for \(what). "
            : "This updates your existing rule for \(r.app.name) to “\(preview.title())” and turns it on. "
        text += "Rules that name a specific server or port still take precedence over it."
        return text
    }
}

#Preview("Applications") { ApplicationsScreen().environment(AppModel.preview).frame(width: 1000, height: 700) }
