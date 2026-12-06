import SwiftUI
import EgronCore

extension RuleRow {
    /// Rows as they are evaluated, numbered, with a header where a separator's stretch begins. Empty separators have
    /// no place in the order and are listed last.
    static func inOrder(_ rows: [RuleRow], order: [UUID], separators: [RuleSeparator], searching: Bool, filtered: Bool,
                        byApplication: Bool = false, collapsedApps: Set<String> = [],
                        places: [UUID: UUID] = [:]) -> [RuleRow] {
        let position = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let sorted = rows.map { row in
            var row = row
            row.position = position[row.id].map { $0 + 1 }
            return row
        }.sorted { ($0.position ?? .max) < ($1.position ?? .max) }
        var blockCount = 0
        func arranged(_ members: [RuleRow], prefix: String) -> [RuleRow] {
            byApplication ? runs(members, collapsed: searching ? [] : collapsedApps, prefix: prefix, blockCount: &blockCount) : members
        }
        guard !separators.isEmpty else { return arranged(sorted, prefix: "") }
        let holders = sorted.map { $0.isBlocklist ? separators.holder(of: $0.id) : separators.holder(for: $0.rule) }
        var result: [RuleRow] = []
        var previous: UUID?
        // The rows since the last header or section change, which application blocks are made within.
        var segment: [RuleRow] = []
        var segmentSection: UUID?
        func flush() {
            result += arranged(segment, prefix: segmentSection.map { "\($0.uuidString)/" } ?? "")
            segment = []
        }
        for (row, holder) in zip(sorted, holders) {
            if holder?.id != segmentSection {
                flush()
                segmentSection = holder?.id
            }
            if let holder, holder.id != previous {
                let members = zip(sorted, holders).filter { $0.1?.id == holder.id }.map(\.0)
                result.append(header(holder, count: members.count, ruleCount: members.filter { !$0.isBlocklist }.count))
            }
            previous = holder?.id
            guard let holder else { segment.append(row); continue }
            guard searching || !holder.isCollapsed else { continue }
            var member = row
            member.separatorID = holder.id
            member.separatorColor = holder.color
            segment.append(member)
        }
        flush()
        if !searching, !filtered {
            let used = Set(holders.compactMap { $0?.id })
            var firstOf: [UUID: Int] = [:]
            for (row, holder) in zip(sorted, holders) {
                if let id = holder?.id, firstOf[id] == nil { firstOf[id] = row.position }
            }
            for separator in separators where !used.contains(separator.id) {
                // Above the first thing at or after its place; without one, at the end.
                let place = places[separator.id] ?? (separator.automatic == .temporary ? order.first : nil)
                let at = place.flatMap { position[$0] }.flatMap { wanted in
                    result.firstIndex { row in
                        let own = row.separator.flatMap { firstOf[$0.separator.id] } ?? row.position
                        return own.map { $0 > wanted } ?? false
                    }
                }
                result.insert(header(separator, count: 0, ruleCount: 0), at: at ?? result.endIndex)
            }
        }
        return result
    }

    /// Rules of one application standing next to each other become a block. Only neighbours: the list stays the order
    /// rules are read in.
    private static func runs(_ rows: [RuleRow], collapsed: Set<String>, prefix: String, blockCount: inout Int) -> [RuleRow] {
        let runs = rows.reduce(into: [[RuleRow]]()) { runs, row in
            if let last = runs.last?.last, !last.isBlocklist, !row.isBlocklist, AppBlock.key(for: last.rule) == AppBlock.key(for: row.rule) {
                runs[runs.count - 1].append(row)
            } else {
                runs.append([row])
            }
        }
        return runs.flatMap { members -> [RuleRow] in
            let first = members[0]
            guard !first.isBlocklist else { return members }
            let key = "\(prefix)ordered/\(AppBlock.key(for: first.rule))#\(first.id.uuidString)"
            let isSingle = members.count == 1
            if !isSingle { blockCount += 1 }
            let isShaded = !isSingle && !blockCount.isMultiple(of: 2)
            if !isSingle, collapsed.contains(key) {
                var row = collapsedRow(members, key: key, isShaded: isShaded)
                row.position = first.position
                row.separatorID = first.separatorID
                row.separatorColor = first.separatorColor
                return [row]
            }
            return members.enumerated().map { index, row in
                var row = row
                row.group = AppBlock(isFirst: index == 0, isLast: index == members.count - 1, isShaded: isShaded,
                                     isSingle: isSingle, via: AppBlock.via(for: row.rule.condition.app), key: key)
                return row
            }
        }
    }
}

extension RulesScreen {
    /// The ids standing next to `id` in the order, in its section and for its application, itself included.
    private func run(around id: UUID, in order: [UUID]) -> [UUID] {
        guard let at = order.firstIndex(of: id), let rule = model.rule(id: id) else { return [id] }
        let key = AppBlock.key(for: rule), section = model.section(id)
        let belongs = { (other: UUID) in
            model.section(other) == section && model.rule(id: other).map { AppBlock.key(for: $0) } == key
        }
        let start = order[..<at].lastIndex { !belongs($0) }.map { $0 + 1 } ?? 0
        let end = order[at...].firstIndex { !belongs($0) } ?? order.count
        return Array(order[start..<end])
    }

    /// The first entry of a separator in the order, shown or not.
    private func firstInOrder(of separator: UUID) -> UUID? {
        model.evaluationOrder?.first { model.section($0) == separator } ?? model.place(of: separator)
    }

    /// A drop between rows, top to bottom: what was dragged goes exactly there, into the section above the gap.
    func dropInOrder(at offset: Int, payloads: [String], rows: [RuleRow]) {
        let ids = RuleDrag.ids(from: payloads)
        guard canReorder, offersSeparators, !ids.isEmpty else { return }
        let below = offset < rows.count ? rows[offset] : nil
        let above = offset > 0 && offset <= rows.count ? rows[offset - 1] : nil
        let target = below.flatMap { row in
            row.separator.map { firstInOrder(of: $0.separator.id) } ?? row.movableIDs.first
        }
        if let added = model.automaticSeparator(draggedAs: ids) { return model.moveSeparatorBlock(added, before: target) }
        if let moved = ids.first(where: { id in model.ruleSeparators.contains { $0.id == id } }) {
            return model.moveSeparatorBlock(moved, before: target)
        }
        // Below a closed separator is outside it.
        let section = above.flatMap { row in
            row.separator.map { $0.separator.isCollapsed ? below?.separatorID : $0.separator.id } ?? row.separatorID
        }
        if ids.contains(where: { model.group(id: $0) != nil }) { return model.assignGroups(ids, toSeparator: section) }
        model.moveInOrder(ids, before: target, separator: section)
    }

    @ViewBuilder
    func orderMenu(for ids: Set<UUID>, rows: [RuleRow]) -> some View {
        if model.isTopToBottom, canReorder, offersSeparators, let order = model.evaluationOrder {
            if let header = rows.first(where: { ids.contains($0.id) && $0.separator != nil })?.separator {
                let separator = header.separator.id
                let first = order.firstIndex { model.section($0) == separator }
                let last = order.lastIndex { model.section($0) == separator }
                Button("Move to Top", systemImage: "arrow.up.to.line") { model.moveSeparatorBlock(separator, before: order.first) }
                    .disabled(first == 0)
                Button("Move to Bottom", systemImage: "arrow.down.to.line") { model.moveSeparatorBlock(separator, before: nil) }
                    .disabled(last == order.count - 1)
            } else {
                // A closed block stands for every rule in it.
                let moved = rows.filter { ids.contains($0.id) }.flatMap(\.movableIDs).filter(order.contains)
                if let first = moved.first, let last = moved.last,
                   let start = order.firstIndex(of: first), let end = order.firstIndex(of: last) {
                    let section = model.section(first)
                    let block = run(around: first, in: order)
                    // A whole application block steps over a whole neighbouring block, so neither is split.
                    let isBlock = moved.count > 1 && Set(moved) == Set(block)
                    if groupByApp, block.count > 1, !Set(block).isSubset(of: Set(moved)) {
                        Button("Select Application Block", systemImage: "checklist") { selection = Set(block) }
                    }
                    // Top and bottom of the whole list leave any separator; one step stays with the neighbour.
                    Menu("Move", systemImage: "arrow.up.arrow.down") {
                        Button("Move to Top") { model.moveInOrder(moved, before: order.first, separator: nil) }
                        Button("Move Up") {
                            let neighbour = order[start - 1]
                            let target = isBlock ? run(around: neighbour, in: order).first : neighbour
                            model.moveInOrder(moved, before: target, separator: model.section(neighbour))
                        }
                        .disabled(start == 0)
                        Button("Move Down") {
                            let next = order[end + 1]
                            let last = isBlock ? run(around: next, in: order).last.flatMap { order.firstIndex(of: $0) } ?? end + 1 : end + 1
                            model.moveInOrder(moved, before: last + 1 < order.count ? order[last + 1] : nil, separator: model.section(next))
                        }
                        .disabled(end >= order.count - 1)
                        Button("Move to Bottom") { model.moveInOrder(moved, before: nil, separator: nil) }
                        if section != nil, model.section(last) == section {
                            Divider()
                            Button("Move to Top of Separator") {
                                model.moveInOrder(moved, before: order.first { model.section($0) == section }, separator: section)
                            }
                        }
                    }
                }
            }
        }
    }
}
