import SwiftUI
import EgronCore

/// Drag payload for rules: a plain string so it stays inside the app (never a file or URL).
enum RuleDrag {
    private static let prefix = "egron.rule:"
    static func payload(_ id: UUID) -> String { prefix + id.uuidString }
    static func ids(from payloads: [String]) -> [UUID] {
        payloads.compactMap { $0.hasPrefix(prefix) ? UUID(uuidString: String($0.dropFirst(prefix.count))) : nil }
    }
}

private struct RuleStatCell: View {
    let stats: RuleStats
    let showDate: Bool

    var body: some View {
        Text(showDate ? TimeText.since(stats.lastMatch) : Formatting.count(stats.count))
            .tabularNumbers().foregroundStyle(.secondary)
    }
}

extension RulesScreen {
    @ViewBuilder
    func rulesTable(rows: [RuleRow], allCount: Int) -> some View {
        if allCount == 0 {
            emptyState(allCount: allCount)
        } else {
            filledRulesTable(rows: rows, allCount: allCount)
        }
    }

    private func filledRulesTable(rows: [RuleRow], allCount: Int) -> some View {
        Table(of: RuleRow.self, selection: $selection, sortOrder: $sortOrder, columnCustomization: $columns) {
            TableColumn("On", value: \.enabledSort) { row in
                Toggle("Enabled", isOn: Binding(get: { row.rule.isEnabled }, set: { model.setRuleEnabled(row.id, $0) }))
                    .labelsHidden().toggleStyle(.checkbox).disabled(model.isSubscribed(row.rule))
                    .help(row.rule.isEnabled ? "Turn this rule off" : "Turn this rule on")
            }
            .width(48)
            .customizationID("enabled")

            TableColumn("Action", value: \.actionSort) { row in
                RuleActionIcon(action: row.rule.action).opacity(row.isInert ? 0.45 : 1)
            }
            .width(58)
            .customizationID("action")

            TableColumn("Application", value: \.appName) { row in
                HStack(spacing: Theme.Spacing.s) {
                    appIcon(for: row.rule)
                    Text(row.appName).fontWeight(.medium).lineLimit(1)
                }
                .opacity(row.isInert ? 0.5 : 1)
            }
            .width(min: 90, ideal: 160)
            .customizationID("application")

            TableColumn("Server", value: \.serverText) { row in
                HStack(spacing: Theme.Spacing.s) {
                    Text(row.serverText).lineLimit(1).truncationMode(.middle)
                        .help(row.rule.localizedName(appGroups: model.appGroups))
                    if row.rule.isPriority { TagLabel("Priority", tone: .info) }
                    if let schedule = row.rule.schedule { ScheduleStatus(rule: row.rule, schedule: schedule, isInert: row.isInert) }
                    if let kind = row.suggestion { TagLabel(verbatim: kind.localizedTag, tone: kind.tone) }
                }
                .opacity(row.isInert ? 0.5 : 1)
            }
            .width(min: 100, ideal: 220)
            .customizationID("server")

            TableColumn("Port", value: \.portText) { row in
                Text(row.portText).tabularNumbers().foregroundStyle(.secondary).lineLimit(1).opacity(row.isInert ? 0.5 : 1)
            }
            .width(min: 56, ideal: 80)
            .customizationID("port")

            TableColumn("Direction", value: \.directionSort) { row in
                Image(systemName: row.rule.condition.direction.symbolName).foregroundStyle(.secondary)
                    .accessibilityLabel(row.rule.condition.direction.accessibilityTitle)
                    .help(row.rule.condition.direction.accessibilityTitle)
                    .opacity(row.isInert ? 0.5 : 1)
            }
            .width(min: 56, ideal: 88, max: 100)
            .customizationID("direction")

            TableColumn("Lifetime", value: \.lifetimeSort) { row in
                LifetimeText(lifetime: row.rule.lifetime).foregroundStyle(.secondary).lineLimit(1).opacity(row.isInert ? 0.5 : 1)
            }
            .width(min: 70, ideal: 110)
            .customizationID("lifetime")
            .defaultVisibility(.hidden)

            trailingColumns
        } rows: {
            ForEach(rows) { row in
                TableRow(row).draggable(RuleDrag.payload(row.id))
            }
            .dropDestination(for: String.self) { offset, payloads in
                dropOnTable(at: offset, payloads: payloads, rows: rows)
            }
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            ruleMenu(for: ids)
        } primaryAction: { ids in
            edit(ids)
        }
        .onDeleteCommand { requestDelete(selection) }
        .onKeyPress(.return) {
            guard !selection.isEmpty else { return .ignored }
            edit(selection)
            return .handled
        }
        .alternatingRowBackgrounds(rows.isEmpty ? .disabled : .enabled)
        .overlay {
            if rows.isEmpty { emptyState(allCount: allCount) }
        }
    }

    /// The last columns, apart because a column builder takes at most 10.
    @TableColumnBuilder<RuleRow, KeyPathComparator<RuleRow>>
    var trailingColumns: some TableColumnContent<RuleRow, KeyPathComparator<RuleRow>> {
        TableColumn("Group", value: \.groupName) { row in
            HStack(spacing: 5) {
                Circle().fill(Theme.color(for: row.groupColor)).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(row.groupName).lineLimit(1)
            }
            .foregroundStyle(.secondary).opacity(row.isInert ? 0.5 : 1)
        }
        .width(min: 80, ideal: 110)
        .customizationID("group")

        TableColumn("Last Match", value: \.lastMatchedSort) { row in
            RuleStatCell(stats: row.stats, showDate: true)
                .opacity(row.isInert ? 0.5 : 1)
        }
        .width(min: 60, ideal: 72)
        .customizationID("lastMatch")

        TableColumn("Matches", value: \.matchCount) { row in
            RuleStatCell(stats: row.stats, showDate: false)
                .frame(maxWidth: .infinity, alignment: .trailing).opacity(row.isInert ? 0.5 : 1)
        }
        .width(min: 56, ideal: 76)
        .customizationID("matches")

        TableColumn("Created", value: \.rule.createdAt) { row in
            Text(row.rule.createdAt, format: .dateTime.day().month(.abbreviated).year()).tabularNumbers().foregroundStyle(.secondary).lineLimit(1)
                .opacity(row.isInert ? 0.5 : 1)
        }
        .width(min: 70, ideal: 96)
        .customizationID("created")
        .defaultVisibility(.hidden)
    }

    @ViewBuilder
    func appIcon(for rule: Rule) -> some View {
        switch rule.condition.app {
        case .app(let ref): AppIconTile(ref: ref, size: 18)
        case .any: Image(systemName: "app.dashed").frame(width: 18, height: 18).foregroundStyle(.secondary).accessibilityHidden(true)
        case .group: Image(systemName: "square.stack.3d.up").frame(width: 18, height: 18).foregroundStyle(.secondary).accessibilityHidden(true)
        case .appleServices: Image(systemName: "lock.shield.fill").frame(width: 18, height: 18).foregroundStyle(Theme.accent).accessibilityHidden(true)
        }
    }

    @ViewBuilder
    func emptyState(allCount: Int) -> some View {
        if case .group(let id) = effectiveScope, let list = model.blocklists.first(where: { $0.ruleGroupID == id }),
           !model.rules.contains(where: { $0.groupID == id }) {
            ContentUnavailableView {
                Label("Blocklist", systemImage: "shield.lefthalf.filled")
            } actions: {
                Button("View Blocklist (\(list.entryCount) entries)") {
                    model.selectedBlocklistID = list.id
                    model.navigate(to: .blocklists)
                }
            }
        } else if allCount == 0 {
            ContentUnavailableView {
                Label("No Rules Yet", systemImage: "list.bullet.rectangle")
            } description: {
                Text("Rules you create, or approve when Egron asks about a connection, appear here.")
            } actions: {
                Button("New Rule") { model.presentNewRuleEditor() }.buttonStyle(.borderedProminent)
                Button("Import Rules…") { chooseImport() }
            }
        } else if !searchQuery.isEmpty {
            ContentUnavailableView.search(text: searchQuery)
        } else {
            ContentUnavailableView {
                Label("No Matching Rules", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text(effectiveScope == .all ? "No rule matches the current filter." : "No rule in this group matches the current filter.")
            } actions: {
                if actionFilter != .all || quickFilter != .none {
                    Button("Clear Filters") { actionFilter = .all; quickFilter = .none }
                }
                if effectiveScope != .all { Button("Show All Rules") { scope = .all } }
                if actionFilter == .all && quickFilter == .none && effectiveScope != .all { Button("New Rule") { model.presentNewRuleEditor() } }
            }
        }
    }
}
