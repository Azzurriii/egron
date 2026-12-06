import Foundation

/// Keeps the top to bottom order (`RuleEngine.Configuration.order`) complete and its sections in one piece.
/// `section` is the list section an id belongs to (a separator), nil outside every one.
public enum EvaluationOrder {
    /// Drops ids that no longer exist, places new ones and keeps each section contiguous.
    public static func reconciled(_ order: [UUID], rules: [Rule], blocklists: [Blocklist], atTop: (Rule) -> Bool = \.isPriority,
                                  section: (UUID) -> UUID?, home: (UUID) -> UUID? = { _ in nil }) -> [UUID] {
        let byID = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let lists = Set(blocklists.map(\.id))
        var seen = Set<UUID>()
        var result = contiguous(order.filter { (byID[$0] != nil || lists.contains($0)) && seen.insert($0).inserted }, section: section)
        // Oldest first, so of two new rules the newer one is placed knowing the older.
        for rule in rules.filter({ !seen.contains($0.id) }).sorted(by: { $0.createdAt < $1.createdAt }) {
            let own = section(rule.id)
            let block = own.flatMap { own in range(of: own, in: result, section: section) }
            let top = atTop(rule)
            // Above whatever would otherwise take all it matches, or it would never decide.
            let covering = result.firstIndex { id in
                if let other = byID[id] { return other.isEnabled && RuleAnalyzer.includes(other, rule) }
                return id == rule.exceptionForBlocklistID
            }
            var index: Int
            if let block {
                index = top ? block.lowerBound : min(max(covering ?? block.upperBound, block.lowerBound), block.upperBound)
            } else if let place = own.flatMap(home) {
                // The first rule of an empty section goes where the section stands.
                index = boundary(result.firstIndex(of: place) ?? result.endIndex, in: result, section: section)
            } else {
                index = top ? 0 : covering ?? result.endIndex
                index = boundary(index, in: result, section: section)
            }
            result.insert(rule.id, at: index)
        }
        for list in blocklists where !seen.contains(list.id) {
            let catchAll = result.firstIndex { id in
                guard let rule = byID[id], !rule.isPriority, case .any = rule.condition.app, case .any = rule.condition.server,
                      case .any = rule.condition.port else { return false }
                return true
            }
            result.insert(list.id, at: boundary(catchAll ?? result.endIndex, in: result, section: section))
        }
        return contiguous(result, section: section)
    }

    /// Moves `ids`, kept in their present order, above `target`, or to the end when it is nil.
    public static func moving(_ ids: Set<UUID>, before target: UUID?, in order: [UUID]) -> [UUID] {
        let moved = order.filter(ids.contains)
        // A target among the moved ones stands for the next one that stays.
        let anchor = target.flatMap { order.firstIndex(of: $0) }.flatMap { i in order[i...].first { !ids.contains($0) } }
        var rest = order.filter { !ids.contains($0) }
        rest.insert(contentsOf: moved, at: anchor.flatMap { rest.firstIndex(of: $0) } ?? rest.endIndex)
        return rest
    }

    /// The same order with every section gathered where most of it already is (its longest run), so one stray id never
    /// drags a whole section to itself.
    public static func contiguous(_ order: [UUID], section: (UUID) -> UUID?) -> [UUID] {
        let sections = order.map(section)
        var members: [UUID: [UUID]] = [:]
        var anchors: [UUID: (start: Int, length: Int)] = [:]
        var start = 0
        for (i, s) in sections.enumerated() {
            if i == 0 || sections[i - 1] != s { start = i }
            guard let s else { continue }
            members[s, default: []].append(order[i])
            if i - start + 1 > anchors[s]?.length ?? 0 { anchors[s] = (start, i - start + 1) }
        }
        return order.indices.flatMap { i -> [UUID] in
            guard let s = sections[i] else { return [order[i]] }
            return anchors[s]?.start == i ? members[s] ?? [] : []
        }
    }

    /// Ids that join a section move to its end; the section stays where it is.
    public static func joining(_ order: [UUID], from old: (UUID) -> UUID?, to new: (UUID) -> UUID?,
                               home: (UUID) -> UUID? = { _ in nil }) -> [UUID] {
        let newcomers = order.filter { id in
            guard let s = new(id), old(id) != s else { return false }
            return home(s) != nil || order.contains { old($0) == s && new($0) == s }
        }
        guard !newcomers.isEmpty else { return order }
        let moved = Set(newcomers)
        var result = order.filter { !moved.contains($0) }
        for id in newcomers {
            guard let s = new(id) else { continue }
            if let last = result.lastIndex(where: { new($0) == s }) {
                result.insert(id, at: last + 1)
            } else {
                let place = home(s).flatMap { result.firstIndex(of: $0) } ?? result.endIndex
                result.insert(id, at: boundary(place, in: result, section: new))
            }
        }
        return result
    }

    /// `ids` put in the sequence `wanted` gives them, using the places they already hold in each section.
    public static func arranged(_ ids: Set<UUID>, like wanted: [UUID], in order: [UUID], section: (UUID) -> UUID?) -> [UUID] {
        let rank = Dictionary(wanted.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let moving = ids.filter { rank[$0] != nil }
        var queues = Dictionary(grouping: order.filter(moving.contains), by: section)
            .mapValues { $0.sorted { rank[$0] ?? 0 < rank[$1] ?? 0 }[...] }
        return order.map { id in moving.contains(id) ? queues[section(id)]?.popFirst() ?? id : id }
    }

    private static func range(of wanted: UUID, in order: [UUID], section: (UUID) -> UUID?) -> Range<Int>? {
        guard let first = order.firstIndex(where: { section($0) == wanted }),
              let last = order.lastIndex(where: { section($0) == wanted }) else { return nil }
        return first..<last + 1
    }

    /// An outside id never lands inside a section: the index moves up to where that section starts.
    private static func boundary(_ index: Int, in order: [UUID], section: (UUID) -> UUID?) -> Int {
        guard index < order.count, let s = section(order[index]) else { return index }
        return order.firstIndex { section($0) == s } ?? index
    }
}
