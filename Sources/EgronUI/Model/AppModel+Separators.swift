import Foundation
import EgronCore

/// A named, colored section of the All Rules list. It only arranges the list: a rule keeps its rule group,
/// profiles and precedence whichever section it sits in. Members are rule or blocklist ids.
public struct RuleSeparator: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var color: GroupColor
    public var members: Set<UUID>
    public var isCollapsed: Bool
    /// Listed after the rules that are in no separator, instead of before them. Optional so older settings decode.
    public var isBelow: Bool?

    public init(id: UUID = UUID(), name: String, color: GroupColor, members: Set<UUID> = [], isCollapsed: Bool = false) {
        self.id = id; self.name = name; self.color = color; self.members = members; self.isCollapsed = isCollapsed
    }

    public var isAtBottom: Bool { isBelow == true }
}

extension AppModel {
    @discardableResult
    public func addSeparator(name: String, color: GroupColor) -> RuleSeparator {
        let separator = RuleSeparator(name: name, color: color)
        ruleSeparators.insert(separator, at: ruleSeparators.firstIndex(where: \.isAtBottom) ?? ruleSeparators.endIndex)
        persistSeparators()
        return separator
    }

    public func updateSeparator(_ separator: RuleSeparator) {
        guard let i = ruleSeparators.firstIndex(where: { $0.id == separator.id }) else { return }
        ruleSeparators[i] = separator
        persistSeparators()
    }

    /// The rules in it stay; they only leave the section.
    public func deleteSeparator(_ id: UUID) {
        ruleSeparators.removeAll { $0.id == id }
        persistSeparators()
    }

    /// The list's sections in order; nil stands for the rules that are in no separator.
    var separatorSlots: [UUID?] {
        ruleSeparators.filter { !$0.isAtBottom }.map(\.id) + [nil] + ruleSeparators.filter(\.isAtBottom).map(\.id)
    }

    /// One step up or down, over a separator or over the other rules.
    public func moveSeparator(_ id: UUID, by offset: Int) {
        var slots = separatorSlots
        guard let i = slots.firstIndex(of: id), slots.indices.contains(i + offset) else { return }
        slots.swapAt(i, i + offset)
        arrangeSeparators(slots)
    }

    public func moveSeparatorToEnd(_ id: UUID, bottom: Bool) {
        var slots = separatorSlots.filter { $0 != id }
        slots.insert(id, at: bottom ? slots.endIndex : slots.startIndex)
        arrangeSeparators(slots)
    }

    /// Puts a separator just above another one, or next to the other rules when `other` is nil.
    public func moveSeparator(_ id: UUID, before other: UUID?, afterRules: Bool = false) {
        guard id != other, ruleSeparators.contains(where: { $0.id == id }) else { return }
        var slots = separatorSlots.filter { $0 != id }
        guard let i = slots.firstIndex(of: other) else { return }
        slots.insert(id, at: other == nil && afterRules ? i + 1 : i)
        arrangeSeparators(slots)
    }

    private func arrangeSeparators(_ slots: [UUID?]) {
        let rules = slots.firstIndex(of: nil) ?? slots.endIndex
        let next = slots.enumerated().compactMap { position, id -> RuleSeparator? in
            guard var separator = ruleSeparators.first(where: { $0.id == id }) else { return nil }
            separator.isBelow = position > rules ? true : nil
            return separator
        }
        guard next != ruleSeparators else { return }
        ruleSeparators = next
        persistSeparators()
    }

    public func setSeparatorsCollapsed(_ collapsed: Bool) {
        let next = ruleSeparators.map { separator in
            var separator = separator
            separator.isCollapsed = collapsed
            return separator
        }
        guard next != ruleSeparators else { return }
        ruleSeparators = next
        persistSeparators()
    }

    /// Moves rules or blocklists into a separator, or out of every one when `separatorID` is nil.
    public func assign(_ ids: some Sequence<UUID>, toSeparator separatorID: UUID?) {
        // A separator never goes inside another.
        let moved = Set(ids).subtracting(ruleSeparators.map(\.id))
        guard !moved.isEmpty else { return }
        let next = ruleSeparators.map { separator in
            var separator = separator
            if separator.id == separatorID { separator.members.formUnion(moved) } else { separator.members.subtract(moved) }
            return separator
        }
        guard next != ruleSeparators else { return }
        ruleSeparators = next
        persistSeparators()
    }

    private func persistSeparators() {
        guard let data = try? JSONEncoder().encode(ruleSeparators) else { return }
        persist(.setting(StoreKey.ruleSeparators, String(decoding: data, as: UTF8.self)))
    }
}
