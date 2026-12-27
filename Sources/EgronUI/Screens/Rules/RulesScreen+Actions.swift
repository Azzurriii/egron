import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EgronCore

extension RulesScreen {

    /// Selects a rule and makes sure the table shows it (clears filters that would hide it).
    func reveal(_ id: UUID) {
        guard let rule = model.rule(id: id) else { return }
        if case .group(let g) = effectiveScope, g != rule.groupID { scope = .all }
        let hidden = !actionFilter.accepts(rule.action)
        if hidden { actionFilter = .all }
        if quickFilter != .none { quickFilter = .none }
        let query = searchQuery
        if !query.isEmpty {
            let probe = model.ruleRows(suggestions: [:]).first { $0.id == id }
            if let probe, !probe.matches(search: query) { model.searchText = "" }
        }
        if selection != [id] { selection = [id] }
    }

    func orderedRules(_ ids: Set<UUID>) -> [Rule] {
        model.rules.filter { ids.contains($0.id) }
    }

    func edit(_ ids: Set<UUID>) {
        guard let rule = orderedRules(ids).first else { return }
        model.presentRuleEditor(editing: rule)
    }

    func duplicate(_ ids: Set<UUID>) {
        let copies = orderedRules(ids).compactMap { model.duplicateRule($0.id) }
        if !copies.isEmpty { selection = Set(copies.map(\.id)) }
    }

    func setEnabled(_ ids: Set<UUID>, _ enabled: Bool) {
        for rule in orderedRules(ids) { model.setRuleEnabled(rule.id, enabled) }
    }

    func setPriority(_ ids: Set<UUID>, _ isPriority: Bool) {
        for rule in orderedRules(ids) { model.setRulePriority(rule.id, isPriority) }
    }

    func moveRules(_ ids: [UUID], to group: RuleGroup) {
        for id in ids { model.moveRule(id, toGroup: group.id) }
    }

    func requestDelete(_ ids: Set<UUID>) {
        let rules = orderedRules(ids)
        guard !rules.isEmpty, !rules.contains(where: { model.isSubscribed($0) }) else { return }
        pendingDelete = DeleteRequest(ids: rules.map(\.id))
    }

    func performDelete(_ request: DeleteRequest) {
        for id in request.ids { model.deleteRule(id) }
        selection.subtract(request.ids)
    }

    func deleteTitle(_ request: DeleteRequest?) -> String {
        guard let request else { return "Delete rules?" }
        if request.ids.count == 1, let r = model.rule(id: request.ids[0]) { return String(localized: "Delete “\(model.ruleTitle(r))”?") }
        return String(localized: "Delete \(request.ids.count) rules?")
    }

    func deleteMessage(_ request: DeleteRequest) -> String { "This can’t be undone." }

    @ViewBuilder
    func ruleMenu(for ids: Set<UUID>) -> some View {
        let rules = orderedRules(ids)
        if !rules.isEmpty, !rules.contains(where: { model.isSubscribed($0) }) {
            Button("Edit…", systemImage: "pencil") { edit(ids) }
            Button("Duplicate", systemImage: "plus.square.on.square") { duplicate(ids) }
            Divider()
            if rules.contains(where: { !$0.isEnabled }) { Button("Turn On", systemImage: "checkmark.circle") { setEnabled(ids, true) } }
            if rules.contains(where: { $0.isEnabled }) { Button("Turn Off", systemImage: "poweroff") { setEnabled(ids, false) } }
            if rules.contains(where: { !$0.isPriority }) { Button("Set as Priority Rule", systemImage: "arrow.up.to.line") { setPriority(ids, true) } }
            if rules.contains(where: { $0.isPriority }) { Button("Clear Priority", systemImage: "arrow.down.to.line") { setPriority(ids, false) } }
            Menu("Move to Group", systemImage: "folder") {
                ForEach(model.groups.filter { $0.subscription == nil }) { group in
                    Button(group.name) { moveRules(rules.map(\.id), to: group) }
                        .disabled(rules.allSatisfy { $0.groupID == group.id })
                }
            }
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive) { requestDelete(ids) }
        }
    }

    /// A drop between table rows: reorder inside a group, or move into the group of the row it was dropped at.
    func dropOnTable(at offset: Int, payloads: [String], rows: [RuleRow]) {
        guard canReorder, !rows.isEmpty else { return }
        let dropped = RuleDrag.ids(from: payloads).compactMap { model.rule(id: $0) }
        guard !dropped.isEmpty, !dropped.contains(where: { model.isSubscribed($0) }) else { return }
        let target: Rule? = offset < rows.count ? rows[offset].rule : nil
        let targetGroupID = target?.groupID ?? rows[rows.count - 1].rule.groupID
        guard let group = model.group(id: targetGroupID), group.subscription == nil else { return }
        for r in dropped where r.groupID != targetGroupID { model.moveRule(r.id, toGroup: targetGroupID) }
        let movedIDs = Set(dropped.map(\.id))
        let ordered = model.rules(in: group)
        let sources = IndexSet(ordered.indices.filter { movedIDs.contains(ordered[$0].id) })
        guard !sources.isEmpty else { return }
        let destination = target.flatMap { t in ordered.firstIndex { $0.id == t.id } } ?? ordered.count
        model.moveRules(in: group, fromOffsets: sources, toOffset: destination)
    }

    func chooseImport() {
        guard model.requirePro(.rulesTransfer) else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Rules")
        panel.message = String(localized: "Choose an Egron, Little Snitch or LuLu rules file.")
        panel.allowedContentTypes = [.json, .littleSnitchRules]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await prepareImport(from: url) }
    }

    /// Reads and validates the file (as data only) before asking how to import it.
    func prepareImport(from url: URL) async {
        do {
            let data = try await Task.detached(priority: .userInitiated) { () throws -> Data in
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= RulesArchive.maxBytes else { throw RulesArchive.ImportError.tooLarge }
                return try Data(contentsOf: url)
            }.value
            let isLittleSnitch = url.pathExtension.lowercased() == "lsrules"
            let policy = try await Task.detached(priority: .userInitiated) { () -> FirewallImport? in
                if !isLittleSnitch, let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   root["version"] != nil, root["groups"] != nil { return nil }
                return try FirewallImport.readFile(data, littleSnitchOnly: isLittleSnitch)
            }.value
            if let policy {
                transfer = FirewallTransfer(name: url.deletingPathExtension().lastPathComponent, policy: policy)
            } else {
                let archive = try RulesArchive.decode(data)
                pendingImport = PendingImport(data: data, fileName: url.lastPathComponent, ruleCount: archive.rules.count, groupCount: archive.groups.count)
            }
        } catch {
            model.lastError = ModelError(title: String(localized: "Can’t import “\(url.lastPathComponent)”"), message: error.localizedDescription)
        }
    }

    func runImport(_ item: PendingImport, mode: RulesImportMode) {
        do {
            let summary = try model.importRules(from: item.data, mode: mode)
            var text = String(localized: "\(DisplayCount.rules(summary.addedRules)) added")
            if summary.addedGroups > 0 { text += summary.addedGroups == 1 ? String(localized: " in 1 new group") : String(localized: " in \(summary.addedGroups) new groups") }
            if summary.skippedRules > 0 { text += summary.skippedRules == 1 ? String(localized: ", 1 skipped because you already have it") : String(localized: ", \(summary.skippedRules) skipped because you already have them") }
            importResult = text + "."
            selection = []
        } catch {
            model.lastError = ModelError(title: String(localized: "Can’t import “\(item.fileName)”"), message: error.localizedDescription)
        }
    }

    func exportLittleSnitch() {
        guard model.requirePro(.rulesTransfer) else { return }
        do {
            let export = try LittleSnitchExport(rules: model.rules, groups: model.groups)
            transfer = FirewallTransfer(name: "Export Little Snitch Rules", export: export)
        } catch { model.lastError = ModelError(title: "Can’t export rules", message: error.localizedDescription) }
    }

    func exportRules() {
        guard model.requirePro(.rulesTransfer) else { return }
        let data: Data
        do { data = try model.exportRulesJSON() }
        catch { model.lastError = ModelError(title: "Can’t export rules", message: error.localizedDescription); return }
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Rules")
        panel.message = String(localized: "Rules that last only until quit or restart are not included.")
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Egron Rules.json"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try data.write(to: url, options: .atomic) }
        catch { model.lastError = ModelError(title: String(localized: "Can’t save “\(url.lastPathComponent)”"), message: error.localizedDescription) }
    }
}
