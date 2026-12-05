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

    public init(id: UUID = UUID(), name: String, color: GroupColor, members: Set<UUID> = [], isCollapsed: Bool = false) {
        self.id = id; self.name = name; self.color = color; self.members = members; self.isCollapsed = isCollapsed
    }
}

extension AppModel {
    @discardableResult
    public func addSeparator(name: String, color: GroupColor) -> RuleSeparator {
        let separator = RuleSeparator(name: name, color: color)
        ruleSeparators.append(separator)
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

    public func moveSeparator(_ id: UUID, by offset: Int) {
        guard let i = ruleSeparators.firstIndex(where: { $0.id == id }), ruleSeparators.indices.contains(i + offset) else { return }
        ruleSeparators.swapAt(i, i + offset)
        persistSeparators()
    }

    /// Moves rules or blocklists into a separator, or out of every one when `separatorID` is nil.
    public func assign(_ ids: some Sequence<UUID>, toSeparator separatorID: UUID?) {
        let moved = Set(ids)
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
