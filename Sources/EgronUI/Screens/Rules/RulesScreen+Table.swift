import SwiftUI
import EgronCore

/// Drag payload for rules: a plain string so it stays inside the app (never a file or URL).
enum RuleDrag {
    private static let prefix = "egron.rule:"
    static func payload(_ id: UUID) -> String { payload([id]) }
    /// Several ids in one payload are a collapsed application block, dragged as a whole.
    static func payload(_ ids: [UUID]) -> String { prefix + ids.map(\.uuidString).joined(separator: ",") }
    static func ids(from payloads: [String]) -> [UUID] {
        payloads.filter { $0.hasPrefix(prefix) }.flatMap { $0.dropFirst(prefix.count).split(separator: ",").compactMap { UUID(uuidString: String($0)) } }
    }
    static func isBlock(_ payloads: [String]) -> Bool { payloads.contains { $0.hasPrefix(prefix) && $0.contains(",") } }
}

extension RulesScreen {
    @ViewBuilder
    func rulesTable(rows: [RuleRow], allCount: Int) -> some View {
        Table(of: RuleRow.self, selection: $selection, sortOrder: $sortOrder, columnCustomization: $columns) {
            TableColumn("Application", value: \.appName) { row in
                applicationCell(row).opacity(row.isInert ? 0.5 : 1)
            }
            .width(min: 90, ideal: 180)
            .customizationID("application")

            TableColumn("On", value: \.enabledSort) { row in
                enabledCell(row)
            }
            .width(36)
            .customizationID("enabled")

            TableColumn("Action", value: \.actionSort) { row in
                actionCell(row)
            }
            .width(46)
            .customizationID("action")

            TableColumn("Server", value: \.serverText) { row in
                serverCell(row)
            }
            .width(min: 100, ideal: 220)
            .customizationID("server")

            TableColumn("Port", value: \.portText) { row in
                portCell(row)
            }
            .width(min: 56, ideal: 80)
            .customizationID("port")

            TableColumn("Direction", value: \.directionSort) { row in
                directionCell(row)
            }
            .width(min: 56, ideal: 64, max: 80)
            .customizationID("direction")

            TableColumn("Lifetime", value: \.lifetimeText) { row in
                lifetimeCell(row)
            }
            .width(min: 70, ideal: 110)
            .customizationID("lifetime")
            .defaultVisibility(.hidden)

            TableColumn("Group", value: \.groupName) { row in
                groupCell(row)
            }
            .width(min: 80, ideal: 110)
            .customizationID("group")

            // Match count and when the rule last fired, merged into one column: the table
            // builder tops out at ten columns, and these two are the closest pair.
            TableColumn("Matches", value: \.matchCount) { row in
                matchesCell(row)
            }
            .width(min: 64, ideal: 84)
            .customizationID("matches")

            // Live traffic for connections this rule matched. Sortable by last match so a click
            // floats the rules that are actually doing something to the top; the values shown
            // change every second, which is why the sort key is the match, not the traffic.
            TableColumn("Traffic", value: \.lastMatchedSort) { row in
                trafficCell(row)
            }
            .width(min: 96, ideal: 136)
            .customizationID("traffic")
        } rows: {
            ForEach(rows) { row in
                if row.isBlocklist || row.isCollapsed {
                    // Pseudo-row: not draggable, not editable as a rule.
                    TableRow(row)
                } else {
                    TableRow(row).draggable(RuleDrag.payload(row.id))
                }
            }
            .dropDestination(for: String.self) { offset, payloads in
                dropOnTable(at: offset, payloads: payloads, rows: rows)
            }
        }
        .ruleListActions(self, rows: rows, allCount: allCount)
        .onWidthChange { adaptColumns(to: $0) }
    }

    /// Drops the less important columns as the table gets narrower (window at its minimum size, inspector open) and
    /// brings back the ones dropped here when it widens. Columns the user hid themselves stay hidden.
    func adaptColumns(to width: CGFloat) {
        let tiers: [(id: String, minWidth: CGFloat)] = [("group", 680), ("direction", 520), ("matches", 520), ("traffic", 480), ("port", 440)]
        for (id, minWidth) in tiers {
            if width < minWidth {
                if columns[visibility: id] != .hidden {
                    columns[visibility: id] = .hidden
                    autoHiddenColumns.insert(id)
                }
            } else if autoHiddenColumns.remove(id) != nil {
                columns[visibility: id] = .automatic
            }
        }
    }

    /// Grouped, only a block's first row names the application; the others say which program they are for, if any.
    @ViewBuilder
    func applicationCell(_ row: RuleRow) -> some View {
        if let block = row.group, !block.isFirst {
            Text(block.via.map { "via \($0)" } ?? "")
                .foregroundStyle(.secondary).lineLimit(1)
                .padding(.leading, 28 + Theme.Spacing.s * 2)
                .accessibilityLabel(row.appName)
        } else {
            HStack(spacing: Theme.Spacing.s) {
                if let position = row.position {
                    Text("\(position)").font(.caption).foregroundStyle(.secondary).tabularNumbers()
                        .frame(width: 28, alignment: .trailing)
                }
                if row.group?.isSingle == true {
                    Color.clear.frame(width: 10, height: 1)
                } else if let block = row.group {
                    Button { toggleBlock(block.key) } label: {
                        Image(systemName: block.hidden == nil ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                            .frame(width: 10)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(block.hidden == nil ? "Collapse \(row.appName)" : "Expand \(row.appName)")
                }
                if row.isBlocklist {
                    Image(systemName: "shield.lefthalf.filled").frame(width: 18, height: 18).foregroundStyle(.secondary).accessibilityHidden(true)
                } else {
                    appIcon(for: row.rule)
                }
                Text(row.appName).fontWeight(row.group == nil ? .medium : .semibold).lineLimit(1)
                    .help(appPath(row.rule) ?? row.appName)
                if let via = row.group?.via { Text("via \(via)").foregroundStyle(.secondary).lineLimit(1) }
                if let hidden = row.group?.hidden {
                    Text("\(hidden) \(hidden == 1 ? "rule" : "rules")").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if row.group != nil, case .app(let ref) = row.rule.condition.app {
                    Button { monitorApp(ref) } label: { Image(systemName: "binoculars").foregroundStyle(Theme.accent) }
                        .buttonStyle(.plain)
                        .help("Monitor \(row.appName)'s traffic")
                        .accessibilityLabel("Monitor \(row.appName)'s traffic")
                }
            }
        }
    }

    /// Two programs can share a name; the path tells them apart.
    private func appPath(_ rule: Rule) -> String? {
        if case .app(let ref) = rule.condition.app { ref.path } else { nil }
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
    func enabledCell(_ row: RuleRow) -> some View {
        if !row.isCollapsed {
            Toggle("Enabled", isOn: Binding(get: { row.rule.isEnabled }, set: { on in
                if row.isBlocklist { model.toggleBlocklist(row.id) } else { model.setRuleEnabled(row.id, on) }
            }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                .help(row.isBlocklist ? "Turn this subscribed blocklist on or off"
                                      : row.rule.isEnabled ? "Turn this rule off" : "Turn this rule on")
        }
    }

    @ViewBuilder
    func actionCell(_ row: RuleRow) -> some View {
        if !row.isCollapsed {
            RuleActionIcon(action: row.rule.action).opacity(row.isInert ? 0.45 : 1)
        }
    }

    @ViewBuilder
    func serverCell(_ row: RuleRow) -> some View {
        if !row.isCollapsed {
            HStack(spacing: Theme.Spacing.s) {
                Text(row.serverText).lineLimit(1).truncationMode(.middle)
                    .help(row.rule.displayName(appGroups: model.appGroups))
                if row.isBlocklist { TagLabel("Blocklist", tone: .info) }
                if row.rule.extras?.isEmpty == false { TagLabel("Also", tone: .info) }
                if row.rule.isPriority && !model.isTopToBottom { TagLabel("Priority", tone: .info) }
                TimeLeftTag(lifetime: row.rule.lifetime)
                if row.rule.isUnapproved { TagLabel("Unapproved", tone: .warning) }
                if let kind = row.suggestion { TagLabel(kind.tag, tone: kind.tone) }
            }
            .opacity(row.isInert ? 0.5 : 1)
        }
    }

    @ViewBuilder
    func portCell(_ row: RuleRow) -> some View {
        if !row.isCollapsed {
            Text(row.portText).tabularNumbers().foregroundStyle(.secondary).lineLimit(1).opacity(row.isInert ? 0.5 : 1)
        }
    }

    @ViewBuilder
    func directionCell(_ row: RuleRow) -> some View {
        if !row.isCollapsed {
            Image(systemName: row.rule.condition.direction.symbolName).foregroundStyle(.secondary)
                .accessibilityLabel(row.rule.condition.direction.accessibilityTitle)
                .help(row.rule.condition.direction.accessibilityTitle)
                .opacity(row.isInert ? 0.5 : 1)
        }
    }

    @ViewBuilder
    func lifetimeCell(_ row: RuleRow) -> some View {
        if !row.isCollapsed {
            Text(row.lifetimeText).foregroundStyle(.secondary).lineLimit(1).opacity(row.isInert ? 0.5 : 1)
        }
    }

    @ViewBuilder
    func groupCell(_ row: RuleRow) -> some View {
        if !row.isCollapsed {
            HStack(spacing: 5) {
                Circle().fill(Theme.color(for: row.groupColor)).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(row.groupName).lineLimit(1)
            }
            .foregroundStyle(.secondary).opacity(row.isInert ? 0.5 : 1)
        }
    }

    @ViewBuilder
    func matchesCell(_ row: RuleRow) -> some View {
        if !row.isCollapsed {
            VStack(alignment: .trailing, spacing: 1) {
                Text(Formatting.count(row.rule.matchCount)).tabularNumbers()
                if row.rule.matchCount > 0 {
                    Text(Formatting.relativeTime(from: row.rule.lastMatchedAt)).font(.caption2).tabularNumbers()
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .foregroundStyle(.secondary)
            .opacity(row.isInert ? 0.5 : 1)
        }
    }

    @ViewBuilder
    func trafficCell(_ row: RuleRow) -> some View {
        if !row.isCollapsed {
            if let t = row.traffic, t.isActive || t.sent + t.received > 0 {
                VStack(alignment: .trailing, spacing: 1) {
                    if t.rateUp > 0 || t.rateDown > 0 {
                        HStack(spacing: 4) {
                            // Live dot: this rule matched a connection that is up right now.
                            Circle().fill(Theme.allowed).frame(width: 6, height: 6).accessibilityHidden(true)
                                .help("Active: a connection matched by this rule is live")
                            Text(rateText(t)).font(.caption.weight(.medium)).tabularNumbers()
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    Text("\(Formatting.bytes(t.sent + t.received)), \(Formatting.count(t.connections)) \(t.connections == 1 ? "conn" : "conns")")
                        .font(.caption2).tabularNumbers().foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .opacity(row.isInert ? 0.5 : 1)
                .help("Traffic of connections this rule matched. Totals come from the monitor's current list; rates are per second.")
            } else {
                Text("").frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    @ViewBuilder
    func emptyState(allCount: Int) -> some View {
        if allCount == 0 {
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
        } else if case .smart(let list) = model.effectiveRulesScope, list.needsFilter, !model.status.isFiltering {
            ContentUnavailableView {
                Label("Not Available While Only Monitoring", systemImage: list.symbolName)
            } description: {
                Text("Without a running filter, connections are not matched to rules.")
            } actions: {
                Button("Show All Rules") { model.rulesScope = .all }
            }
        } else {
            ContentUnavailableView {
                Label("No Matching Rules", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text(model.effectiveRulesScope == .all
                     ? "No rule matches the current filter."
                     : "No rule in this \(scopeNoun) matches the current filter.")
            } actions: {
                if actionFilter != .all || quickFilter != .none {
                    Button("Clear Filters") { actionFilter = .all; quickFilter = .none }
                }
                if model.effectiveRulesScope != .all { Button("Show All Rules") { model.rulesScope = .all } }
                if actionFilter == .all && quickFilter == .none && model.effectiveRulesScope != .all { Button("New Rule") { model.presentNewRuleEditor() } }
            }
        }
    }

    /// "group" or "list", for the empty-state sentence under a scoped view.
    private var scopeNoun: String {
        if case .smart = model.effectiveRulesScope { return "list" }
        return "group"
    }

    func rateText(_ t: RuleTraffic) -> String {
        let up = t.rateUp >= 1 ? "↑" + Formatting.bytes(UInt64(t.rateUp)) + "/s" : "↑0 B/s"
        let down = t.rateDown >= 1 ? "↓" + Formatting.bytes(UInt64(t.rateDown)) + "/s" : "↓0 B/s"
        return "\(up)  \(down)"
    }
}

extension View {
    /// What the table and the grouped list share: menu, double click, Delete, Return and the empty state.
    func ruleListActions(_ screen: RulesScreen, rows: [RuleRow], allCount: Int) -> some View {
        contextMenu(forSelectionType: UUID.self) { ids in
            screen.ruleMenu(for: ids)
                screen.separatorMenu(for: ids, rows: rows)
                screen.orderMenu(for: ids, rows: rows)
                screen.applicationOrderMenu(for: ids, rows: rows)
                screen.splitMenu(for: ids, rows: rows)
        } primaryAction: { ids in
            if ids.count == 1, let separator = screen.model.ruleSeparators.first(where: { ids.contains($0.id) }) {
                screen.toggleSeparator(separator)
            } else if ids.count == 1, let id = ids.first, screen.model.blocklists.contains(where: { $0.id == id }) {
                screen.model.selectedBlocklistID = id
                screen.model.navigate(to: .blocklists)
            } else {
                screen.edit(ids)
            }
        }
        .onDeleteCommand { screen.requestDelete(screen.selection) }
        .onKeyPress(.return) {
            guard !screen.selection.isEmpty else { return .ignored }
            screen.edit(screen.selection)
            return .handled
        }
        .overlay {
            if rows.isEmpty { screen.emptyState(allCount: allCount) }
        }
    }
}

/// How long a timed rule still has, kept current while it is on screen.
struct TimeLeftTag: View {
    let lifetime: RuleLifetime

    var body: some View {
        if case .until = lifetime {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                if let left = lifetime.timeLeft(at: context.date) { TagLabel(left, tone: .info) }
            }
        }
    }
}
