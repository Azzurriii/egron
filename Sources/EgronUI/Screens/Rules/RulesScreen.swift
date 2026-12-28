import SwiftUI
import EgronCore

/// Rules are never changed without the user asking: Tidy Up only lists suggestions, and every action on them
/// is an explicit button.
struct RulesScreen: View {
    @Environment(AppModel.self) var model

    @State var actionFilter: ActionFilter = .all
    @State var quickFilter: QuickFilter = .none
    @State var sortOrder: [KeyPathComparator<RuleRow>] = []
    @State var selection: Set<UUID> = []
    @State var columns = TableColumnCustomization<RuleRow>()
    @State var showInspector = true
    @State var showTidyUp = false
    @State var pendingDelete: DeleteRequest?
    @State var pendingImport: PendingImport?
    @State var transfer: FirewallTransfer?
    @State var importResult: String?

    struct DeleteRequest: Identifiable {
        let id = UUID()
        var ids: [UUID]
    }

    struct PendingImport: Identifiable {
        let id = UUID()
        var data: Data
        var fileName: String
        var ruleCount: Int
        var groupCount: Int
    }

    /// Picked in the sidebar, under Rules.
    var scope: RulesScope {
        get { model.rulesScope }
        nonmutating set { model.rulesScope = newValue }
    }

    var effectiveScope: RulesScope {
        if case .group(let id) = scope, model.group(id: id) == nil { return .all }
        return scope
    }

    var searchQuery: String { model.searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Drag-to-reorder only makes sense when what is shown is the manual order of complete groups.
    var canReorder: Bool { sortOrder.isEmpty && actionFilter == .all && quickFilter == .none && searchQuery.isEmpty }

    func displayedRows(from all: [RuleRow]) -> [RuleRow] {
        var rows = all
        if case .group(let id) = effectiveScope { rows = rows.filter { $0.rule.groupID == id } }
        if actionFilter != .all { rows = rows.filter { actionFilter.accepts($0.rule.action) } }
        switch quickFilter {
        case .none: break
        case .suggestions: rows = rows.filter { $0.suggestion != nil }
        case .disabled: rows = rows.filter { $0.isInert }
        case .temporary: rows = rows.filter { $0.rule.lifetime != .forever }
        case .scheduled: rows = rows.filter { $0.rule.schedule != nil }
        case .priority: rows = rows.filter { $0.rule.isPriority }
        }
        let query = searchQuery
        if !query.isEmpty { rows = rows.filter { $0.matches(search: query) } }
        if !sortOrder.isEmpty { rows.sort(using: sortOrder) }
        return rows
    }

    var body: some View {
        let suggestions = model.suggestionKinds
        let allRows = model.ruleRows(suggestions: suggestions)
        let rows = displayedRows(from: allRows)
        VStack(spacing: 0) {
            suggestionBanner(suggestions)
            rulesTable(rows: rows, allCount: allRows.count)
        }
        // Leave room for the 300-point sidebar and 280-point inspector at 1100.
        .frame(minWidth: 360, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .screenInspector(isPresented: $showInspector, maxWidth: 440) {
            inspectorContent(suggestions: suggestions)
                // Keep the same sizing contract for empty, single and multiple selections.
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        }
        .navigationTitle(screenTitle)
        .navigationSubtitle(subtitle(shown: rows.count, total: allRows.count, suggestionCount: suggestions.count))
        .toolbar { toolbarContent(shown: rows.count, total: allRows.count, suggestionCount: suggestions.count) }
        .background { keyboardShortcuts }
        .sheet(item: $transfer) { FirewallTransferSheet(transfer: $0) }
        .sheet(isPresented: $showTidyUp) { TidyUpSheet(onReveal: reveal) }
        .confirmationDialog(deleteTitle(pendingDelete), isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { request in
            Button("Delete \(request.ids.count) Rules", role: .destructive) { performDelete(request) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(deleteMessage(request))
        }
        .confirmationDialog("Import “\(pendingImport?.fileName ?? "")”?",
                            isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
                            titleVisibility: .visible, presenting: pendingImport) { item in
            Button("Merge with Existing Rules") { runImport(item, mode: .merge) }
            Button("Replace All Rules", role: .destructive) { runImport(item, mode: .replace) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text([String(localized: "In the file: \([String(localized: "\(item.ruleCount) rules"), String(localized: "\(item.groupCount) groups")].commaJoined).", comment: "The value is a list: “12 rules, 3 groups”."),
                  String(localized: "Merging keeps your rules and adds the ones you don’t have yet. Replacing deletes every current rule and group first.")].sentenceJoined)
        }
        .alert("Import Finished", isPresented: Binding(get: { importResult != nil }, set: { if !$0 { importResult = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(importResult ?? "") }
        .onChange(of: selection) { _, new in
            let single = new.count == 1 ? new.first : nil
            if model.selectedRuleID != single { model.selectedRuleID = single }
        }
        .onChange(of: model.selectedRuleID) { _, id in
            if let id, selection != [id] { reveal(id) }
        }
        .onChange(of: model.rules.count) {
            let live = selection.filter { model.rule(id: $0) != nil }
            if live != selection { selection = live }
        }
        .onAppear { if let id = model.selectedRuleID, model.rule(id: id) != nil { reveal(id) } }
    }

    func openTidyUp() {
        showTidyUp = true
    }

    @ViewBuilder
    func suggestionBanner(_ suggestions: [UUID: RuleSuggestionKind]) -> some View {
        if !suggestions.isEmpty {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.attention).accessibilityHidden(true)
                Text(suggestionSummary(suggestions)).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                Button("Review…") { openTidyUp() }
            }
            .padding(.horizontal, Theme.Spacing.m).padding(.vertical, Theme.Spacing.s)
            .background(Theme.attention.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            .padding([.horizontal, .top], Theme.Spacing.s)
            .accessibilityElement(children: .contain)
        }
    }

    func suggestionSummary(_ suggestions: [UUID: RuleSuggestionKind]) -> String {
        let parts = [RuleSuggestionKind.programChanged, .redundant, .appMissing, .unused].compactMap { kind -> String? in
            let n = suggestions.values.filter { $0 == kind }.count
            guard n > 0 else { return nil }
            switch kind {
            case .redundant: return String(localized: "\(n) redundant rules")
            case .appMissing: return String(localized: "\(n) rules for an app that is no longer installed")
            case .unused: return String(localized: "\(n) rules unused for 90 days")
            case .programChanged: return String(localized: "\(n) rules for a program that changed since the rule was made")
            }
        }
        return [String(localized: "Suggestions: \(parts.commaJoined).", comment: "The value is a list: “2 redundant rules, 1 rule unused for 90 days”."),
                String(localized: "Nothing changes until you decide.")].sentenceJoined
    }

    @ToolbarContentBuilder
    func toolbarContent(shown: Int, total: Int, suggestionCount: Int) -> some ToolbarContent {
        ToolbarItem {
            Picker("Show", selection: $actionFilter) {
                ForEach(ActionFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .help("Show rules by action")
        }
        ToolbarItem {
            Menu {
                Picker("Filter", selection: $quickFilter) {
                    ForEach(QuickFilter.allCases) { Label($0.title, systemImage: $0.symbolName).tag($0) }
                }
                .pickerStyle(.inline)
                Divider()
                Button("Manual Order", systemImage: "arrow.up.arrow.down") { sortOrder = [] }.disabled(sortOrder.isEmpty)
            } label: {
                Label("Filter", systemImage: quickFilter == .none ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }
            .help("Filter and sort rules")
        }
        ToolbarItem {
            Button { openTidyUp() } label: {
                HStack(spacing: Theme.Spacing.xs) {
                    Image(systemName: "wand.and.sparkles")
                    Text("Tidy Up")
                    if suggestionCount > 0 {
                        Text(verbatim: Formatting.count(suggestionCount)).font(.caption2.weight(.semibold)).tabularNumbers().foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(Theme.attention, in: Capsule())
                    }
                }
            }
            .help("Review suggestions to tidy up your rules")
            .accessibilityLabel("Tidy Up")
            .accessibilityValue(suggestionCount > 0 ? String(localized: "\(suggestionCount) suggestions") : "")
        }
        ToolbarItem {
            Menu {
                Button("Import Rules…", systemImage: "square.and.arrow.down") { chooseImport() }
                Button("Subscribe to Rule Group…", systemImage: "link") {
                    if model.requirePro(.rulesTransfer) { transfer = FirewallTransfer(name: String(localized: "Subscribe to Rule Group")) }
                }
                Button("Export Little Snitch Rules…", systemImage: "square.and.arrow.up") {
                    exportLittleSnitch()
                }.disabled(model.rules.isEmpty)
                Button("Export Rules…", systemImage: "square.and.arrow.up") { exportRules() }.disabled(model.rules.isEmpty)
                Divider()
                Button("New Rule Group…", systemImage: "folder.badge.plus") { model.ruleGroupPrompt = .new }
            } label: {
                Label("Import, Export and Groups", systemImage: "ellipsis.circle")
            }
            .help("Import or export rules, add a group")
        }
        ToolbarItem(placement: .primaryAction) {
            Button { model.presentNewRuleEditor() } label: { Label("New Rule", systemImage: "plus") }
                .help("New rule (⌘N)")
        }
        ToolbarItem {
            Button { showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.trailing") }
                .help(showInspector ? "Hide the rule details" : "Show the rule details")
        }
    }

    var screenTitle: String {
        if case .group(let id) = effectiveScope, let g = model.group(id: id) { return g.name }
        return Route.rules.title
    }

    func subtitle(shown: Int, total: Int, suggestionCount: Int) -> String {
        var parts = [shown == total ? String(localized: "\(total) rules") : String(localized: "\(shown) of \(total) shown", comment: "How many rows a filtered table shows.")]
        if suggestionCount > 0 { parts.append(String(localized: "\(suggestionCount) suggestions")) }
        return parts.commaJoined
    }

    var keyboardShortcuts: some View {
        ZStack {
            Button("Duplicate Rule") { duplicate(selection) }.keyboardShortcut("d", modifiers: .command)
            Button("Edit Rule") { edit(selection) }.keyboardShortcut("e", modifiers: .command)
        }
        .disabled(selection.isEmpty || orderedRules(selection).contains(where: { model.isSubscribed($0) }))
        .opacity(0).frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
    }
}

#Preview("Rules") {
    RulesScreen().environment(AppModel.preview).frame(width: 1100, height: 700)
}
