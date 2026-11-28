import SwiftUI
import EgronCore

/// The Rules section: a group list, the rules table and (in the inspector) the selected rule's details.
///
/// Layout: group source list | rules table | `.inspector`. Rules are never changed without the user asking:
/// Tidy Up only lists suggestions, and every action on them is an explicit button (deletes ask for confirmation).
struct RulesScreen: View {
    @Environment(AppModel.self) var model

    // View state (internal so the extensions in sibling files can use it).
    @State var scope: RulesScope = .all
    @State var actionFilter: ActionFilter = .all
    @State var quickFilter: QuickFilter = .none
    @State var sortOrder: [KeyPathComparator<RuleRow>] = []
    @State var selection: Set<UUID> = []
    @State var columns = TableColumnCustomization<RuleRow>()
    @State var showInspector = true
    /// Columns this screen hid because the table got narrow (restored when it widens again), see `adaptColumns(to:)`.
    @State var autoHiddenColumns: Set<String> = []
    @State var showTidyUp = false
    @State var pendingDelete: DeleteRequest?
    @State var groupPrompt: GroupPrompt?
    @State var groupNameDraft = ""
    @State var groupToDelete: RuleGroup?
    @State var pendingImport: PendingImport?
    @State var importResult: String?

    struct DeleteRequest: Identifiable {
        let id = UUID()
        var ids: [UUID]
    }

    enum GroupPrompt: Identifiable {
        case new
        case rename(RuleGroup)
        var id: String {
            switch self { case .new: "new"; case .rename(let g): g.id.uuidString }
        }
        var title: String { if case .new = self { "New Rule Group" } else { "Rename Group" } }
        var confirmTitle: String { if case .new = self { "Create" } else { "Rename" } }
    }

    struct PendingImport: Identifiable {
        let id = UUID()
        var data: Data
        var fileName: String
        var ruleCount: Int
        var groupCount: Int
    }

    /// The scope with a deleted group folded back to "All Rules".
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
        HSplitView {
            RuleGroupList(scope: $scope, ruleCounts: Dictionary(grouping: allRows, by: { $0.rule.groupID }).mapValues(\.count),
                          totalCount: allRows.count,
                          onNewGroup: { beginGroupPrompt(.new) },
                          onRename: { beginGroupPrompt(.rename($0)) },
                          onDelete: { groupToDelete = $0 },
                          onDropRules: { ids, group in moveRules(ids, to: group) })
                .frame(minWidth: 140, idealWidth: 150, maxWidth: 240)
            VStack(spacing: 0) {
                suggestionBanner(suggestions)
                rulesTable(rows: rows, allCount: allRows.count)
            }
            .frame(minWidth: 400)
        }
        .inspector(isPresented: $showInspector) {
            inspectorContent(suggestions: suggestions)
                .inspectorColumnWidth(min: 280, ideal: 300, max: 440)
        }
        .navigationTitle(Route.rules.title)
        .navigationSubtitle(subtitle(shown: rows.count, total: allRows.count, suggestionCount: suggestions.count))
        .toolbar { toolbarContent(shown: rows.count, total: allRows.count, suggestionCount: suggestions.count) }
        .background { keyboardShortcuts }
        .sheet(isPresented: $showTidyUp) { TidyUpSheet(onReveal: reveal) }
        .confirmationDialog(deleteTitle(pendingDelete), isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { request in
            Button(request.ids.count == 1 ? "Delete Rule" : "Delete \(request.ids.count) Rules", role: .destructive) { performDelete(request) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(deleteMessage(request))
        }
        .alert(groupPrompt?.title ?? "", isPresented: Binding(get: { groupPrompt != nil }, set: { if !$0 { groupPrompt = nil } }),
               presenting: groupPrompt) { prompt in
            TextField("Group name", text: $groupNameDraft)
            Button(prompt.confirmTitle) { commitGroupPrompt(prompt) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete the group “\(groupToDelete?.name ?? "")”?",
                            isPresented: Binding(get: { groupToDelete != nil }, set: { if !$0 { groupToDelete = nil } }),
                            titleVisibility: .visible, presenting: groupToDelete) { group in
            Button("Delete Group and Its Rules", role: .destructive) { model.deleteGroup(group.id); if scope == .group(group.id) { scope = .all } }
            Button("Cancel", role: .cancel) {}
        } message: { group in
            let n = model.rules.filter { $0.groupID == group.id }.count
            Text(n == 0 ? "The group is empty. This can’t be undone." : "This also deletes its \(n) \(n == 1 ? "rule" : "rules"). This can’t be undone.")
        }
        .confirmationDialog("Import “\(pendingImport?.fileName ?? "")”?",
                            isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
                            titleVisibility: .visible, presenting: pendingImport) { item in
            Button("Merge with Existing Rules") { runImport(item, mode: .merge) }
            Button("Replace All Rules", role: .destructive) { runImport(item, mode: .replace) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("The file has \(item.ruleCount) \(item.ruleCount == 1 ? "rule" : "rules") in \(item.groupCount) \(item.groupCount == 1 ? "group" : "groups"). Merging keeps your rules and adds the ones you don’t have yet. Replacing deletes every current rule and group first.")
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

    // MARK: Suggestion banner

    func openTidyUp() {
        if model.requirePro(.tidyUp) { showTidyUp = true }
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

    /// "4 suggestions: 2 redundant rules, 1 rule for an app that is no longer installed, 1 rule unused for 90 days."
    func suggestionSummary(_ suggestions: [UUID: RuleSuggestionKind]) -> String {
        let parts = [RuleSuggestionKind.redundant, .appMissing, .unused].compactMap { kind -> String? in
            let n = suggestions.values.filter { $0 == kind }.count
            guard n > 0 else { return nil }
            return kind == .redundant ? "\(n) redundant \(n == 1 ? "rule" : "rules")" : "\(n) \(n == 1 ? "rule" : "rules") \(kind.pluralSummary)"
        }
        let n = suggestions.count
        return "\(n) \(n == 1 ? "suggestion" : "suggestions"): " + parts.joined(separator: ", ") + ". Nothing changes until you decide."
    }

    // MARK: Toolbar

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
                        Text("\(suggestionCount)").font(.caption2.weight(.semibold)).tabularNumbers().foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(Theme.attention, in: Capsule())
                    }
                }
            }
            .help("Review suggestions to tidy up your rules")
            .accessibilityLabel(suggestionCount > 0 ? "Tidy Up, \(suggestionCount) suggestions" : "Tidy Up")
        }
        ToolbarItem {
            Menu {
                Button("Import Rules…", systemImage: "square.and.arrow.down") { chooseImport() }
                Button("Export Rules…", systemImage: "square.and.arrow.up") { exportRules() }.disabled(model.rules.isEmpty)
                Divider()
                Button("New Rule Group…", systemImage: "folder.badge.plus") { beginGroupPrompt(.new) }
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
        return "All Rules"
    }

    func subtitle(shown: Int, total: Int, suggestionCount: Int) -> String {
        var s = shown == total ? "\(total) \(total == 1 ? "rule" : "rules")" : "\(shown) shown of \(total)"
        if suggestionCount > 0 { s += ", \(suggestionCount) \(suggestionCount == 1 ? "suggestion" : "suggestions")" }
        return s
    }

    // MARK: Keyboard shortcuts

    /// Invisible buttons that carry the rule shortcuts (⌘D duplicate, ⌘E edit) for the window.
    var keyboardShortcuts: some View {
        ZStack {
            Button("Duplicate Rule") { duplicate(selection) }.keyboardShortcut("d", modifiers: .command)
            Button("Edit Rule") { edit(selection) }.keyboardShortcut("e", modifiers: .command)
        }
        .disabled(selection.isEmpty)
        .opacity(0).frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
    }
}

#Preview("Rules") {
    RulesScreen().environment(AppModel.preview).frame(width: 1100, height: 700)
}
