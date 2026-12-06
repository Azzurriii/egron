import SwiftUI
import EgronCore

/// Applications are listed by name until the user places some. The order is a view preference, like what is collapsed.
extension RulesScreen {
    var appOrder: [String] {
        get { (try? JSONDecoder().decode([String].self, from: Data(appOrderJSON.utf8))) ?? [] }
        nonmutating set { appOrderJSON = (try? JSONEncoder().encode(newValue)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
    }

    var splitRows: [UUID: String] {
        get { (try? JSONDecoder().decode([UUID: String].self, from: Data(splitRowsJSON.utf8))) ?? [:] }
        nonmutating set { splitRowsJSON = (try? JSONEncoder().encode(newValue)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
    }

    /// The block a rule is listed in: its application's, unless it was set apart.
    func blockKey(of rule: Rule) -> String { splitRows[rule.id] ?? AppBlock.key(for: rule) }

    /// Sets rules apart as one block of their own and returns its key.
    @discardableResult
    private func split(_ ids: [UUID]) -> String {
        let key = "split:\(UUID().uuidString)"
        // Entries of rules that no longer exist are dropped along the way.
        var next = splitRows.filter { model.rule(id: $0.key) != nil }
        for id in ids { next[id] = key }
        splitRows = next
        return key
    }

    /// Every rule of one block in one section.
    private func rules(of key: String, in section: UUID?, rows: [RuleRow]) -> Set<UUID> {
        Set(rows.filter { $0.separatorID == section && applicationKey($0) == key }.flatMap(\.movableIDs))
    }

    /// A row's application, without the prefix that tells apart its blocks in different separators.
    private func applicationKey(_ row: RuleRow) -> String? {
        guard let key = row.group?.key else { return nil }
        let prefix = row.separatorID.map { "\($0.uuidString)/" } ?? ""
        return key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : key
    }

    /// The applications of one section, as listed.
    private func applications(in section: UUID?, rows: [RuleRow]) -> [String] {
        var seen = Set<String>()
        return rows.filter { $0.separatorID == section }.compactMap(applicationKey).filter { seen.insert($0).inserted }
    }

    private func place(_ key: String, before other: String?, in section: UUID?, rows: [RuleRow]) {
        var keys = applications(in: section, rows: rows).filter { $0 != key }
        keys.insert(key, at: other.flatMap { keys.firstIndex(of: $0) } ?? keys.endIndex)
        appOrder = keys + appOrder.filter { !keys.contains($0) }
    }

    /// Moves what was dragged, and only that, to another block's place in the same section. A whole block moves as
    /// it is; some of its rules leave it for a block of their own.
    func moveApplication(of ids: [UUID], to offset: Int, rows: [RuleRow]) -> Bool {
        guard !model.isTopToBottom, groupByApp, canReorder else { return false }
        let dragged = Set(ids.compactMap { model.rule(id: $0) }.map { blockKey(of: $0) })
        guard dragged.count == 1, let key = dragged.first,
              let source = rows.first(where: { applicationKey($0) == key && $0.movableIDs.contains(ids[0]) }) else { return false }
        let target = offset < rows.count ? rows[offset] : nil
        let above = offset > 0 && offset <= rows.count ? rows[offset - 1] : nil
        // The end of a section is the gap before the next header, or the end of the list.
        let atSectionEnd = (target == nil || target?.separator != nil || target?.separatorID != source.separatorID)
            && above?.separatorID == source.separatorID && above?.separator == nil
        let isWhole = rules(of: key, in: source.separatorID, rows: rows).isSubset(of: ids)
        if atSectionEnd {
            place(isWhole ? key : split(ids), before: nil, in: source.separatorID, rows: rows)
            return true
        }
        guard let target, target.separator == nil, target.separatorID == source.separatorID,
              let other = applicationKey(target), other != key else { return false }
        place(isWhole ? key : split(ids), before: other, in: source.separatorID, rows: rows)
        return true
    }

    @ViewBuilder
    func splitMenu(for ids: Set<UUID>, rows: [RuleRow]) -> some View {
        let picked = rows.filter { ids.contains($0.id) && $0.separator == nil && !$0.isBlocklist && !$0.isCollapsed }
        if !model.isTopToBottom, groupByApp, canReorder, !picked.isEmpty {
            let apart = picked.filter { splitRows[$0.id] != nil }
            // Offered while the rules share their block with others.
            if picked.contains(where: { row in applicationKey(row).map { !rules(of: $0, in: row.separatorID, rows: rows).isSubset(of: ids) } ?? false }) {
                Button("Show Separately", systemImage: "rectangle.on.rectangle") { split(picked.map(\.id)) }
            }
            if !apart.isEmpty {
                Button("Show With Application", systemImage: "arrow.uturn.backward") {
                    splitRows = splitRows.filter { entry in !apart.contains { $0.id == entry.key } }
                }
            }
        }
    }

    @ViewBuilder
    func applicationOrderMenu(for ids: Set<UUID>, rows: [RuleRow]) -> some View {
        if !model.isTopToBottom, groupByApp, canReorder, let row = rows.first(where: { ids.contains($0.id) }), row.separator == nil, let key = applicationKey(row) {
            let keys = applications(in: row.separatorID, rows: rows)
            let i = keys.firstIndex(of: key) ?? 0
            Menu("Move Application", systemImage: "arrow.up.arrow.down") {
                Button("Move to Top") { place(key, before: keys.first, in: row.separatorID, rows: rows) }.disabled(i == 0)
                Button("Move Up") { place(key, before: keys[i - 1], in: row.separatorID, rows: rows) }.disabled(i == 0)
                Button("Move Down") { place(key, before: i + 2 < keys.count ? keys[i + 2] : nil, in: row.separatorID, rows: rows) }
                    .disabled(i >= keys.count - 1)
                Button("Move to Bottom") { place(key, before: nil, in: row.separatorID, rows: rows) }.disabled(i >= keys.count - 1)
                Divider()
                Button("Sort Applications by Name") { appOrder = [] }.disabled(appOrder.isEmpty)
            }
        }
    }
}
