import Foundation
import EgronCore

/// A named, colored section of the All Rules list. It holds rules and blocklists one by one (`members`) and whole
/// rule groups (`groups`). A rule keeps its rule group, profiles and precedence whichever section it sits in; a
/// section that is switched off takes what it holds out of force.
public struct RuleSeparator: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var color: GroupColor
    public var members: Set<UUID>
    public var isCollapsed: Bool
    /// Listed after the rules that are in no separator, instead of before them. Optional so older settings decode.
    public var isBelow: Bool?

    /// Rule groups held whole, so rules added to them later land here too.
    public var groups: Set<UUID>?
    /// Rules of a held group the user took out again.
    public var excluded: Set<UUID>?
    /// Switched off. Optional, like `isBelow`, so older settings decode.
    public var isOff: Bool?
    /// Set for a section that fills itself with the rules in one state; nothing is put in it by hand.
    public var automatic: Automatic?

    public enum Automatic: String, Codable, Sendable, CaseIterable {
        case temporary, unapproved

        public var title: String { rawValue.capitalized }

        /// What dragging this state's list from the sidebar carries.
        var dragID: UUID {
            UUID(uuidString: self == .temporary ? "00000000-0000-0000-0000-7e3b07a07e3b" : "00000000-0000-0000-0000-0aa707ed0aa7")!
        }

        /// Where a rule belongs by its state. Review comes first, so an unapproved temporary rule is unapproved.
        /// Automatic blocks of scanners stay where blocks go, whatever their lifetime.
        static func of(_ rule: Rule, among offered: Set<Automatic>) -> Automatic? {
            if rule.isUnapproved, offered.contains(.unapproved) { return .unapproved }
            if rule.lifetime != .forever, rule.groupID != Scanners.groupID, offered.contains(.temporary) { return .temporary }
            return nil
        }
    }

    public init(id: UUID = UUID(), name: String, color: GroupColor, members: Set<UUID> = [], isCollapsed: Bool = false) {
        self.id = id; self.name = name; self.color = color; self.members = members; self.isCollapsed = isCollapsed
    }

    public var isAtBottom: Bool { isBelow == true }
    public var isActive: Bool { isOff != true }
    public var heldGroups: Set<UUID> { groups ?? [] }
}

extension [RuleSeparator] {
    /// The separator a rule or blocklist sits in: the one naming it, else the one holding its rule group.
    func holder(of id: UUID, group: UUID? = nil, automatic: RuleSeparator.Automatic? = nil) -> RuleSeparator? {
        automatic.flatMap { kind in first { $0.automatic == kind } }
            ?? first { $0.members.contains(id) }
            ?? group.flatMap { group in first { $0.heldGroups.contains(group) && $0.excluded?.contains(id) != true } }
    }

    /// A rule's separator: the automatic one for its state while there is one, else where it was put.
    func holder(for rule: Rule) -> RuleSeparator? {
        holder(of: rule.id, group: rule.groupID,
               automatic: RuleSeparator.Automatic.of(rule, among: Set(compactMap(\.automatic))))
    }
}

extension AppModel {
    @discardableResult
    public func addSeparator(name: String, color: GroupColor) -> RuleSeparator {
        let separator = RuleSeparator(name: name, color: color)
        ruleSeparators.insert(separator, at: ruleSeparators.firstIndex(where: \.isAtBottom) ?? ruleSeparators.endIndex)
        persistSeparators()
        return separator
    }

    /// One of each kind. Temporary rules start above the others, unapproved ones below them, ahead of any catch-all
    /// section there.
    public func addAutomaticSeparator(_ kind: RuleSeparator.Automatic) {
        guard !ruleSeparators.contains(where: { $0.automatic == kind }) else { return }
        var separator = RuleSeparator(name: kind.title, color: kind == .temporary ? .green : .orange)
        separator.automatic = kind
        if kind == .temporary {
            changeSeparatorList { $0.insert(separator, at: 0) }
        } else {
            separator.isBelow = true
            changeSeparatorList { $0.insert(separator, at: $0.firstIndex(where: \.isAtBottom) ?? $0.endIndex) }
        }
    }

    /// The section a drag of a sidebar state list stands for, added when All Rules does not have it yet.
    func automaticSeparator(draggedAs ids: [UUID]) -> UUID? {
        guard let kind = RuleSeparator.Automatic.allCases.first(where: { ids.contains($0.dragID) }) else { return nil }
        addAutomaticSeparator(kind)
        return ruleSeparators.first { $0.automatic == kind }?.id
    }

    /// Rules in an automatic section leave it only by changing state.
    func isHeldByState(_ id: UUID) -> Bool {
        rule(id: id).flatMap { ruleSeparators.holder(for: $0) }?.automatic != nil
    }

    private func changeSeparatorList(_ change: (inout [RuleSeparator]) -> Void) {
        var next = ruleSeparators
        change(&next)
        joinInOrder(next)
        ruleSeparators = next
        // Its rules are placed anew, as rules entering a section are.
        replaceInOrder(Set(rules.filter { next.holder(for: $0)?.automatic != nil }.map(\.id)))
        persistSeparators()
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

    /// Whether a rule or blocklist in this separator decided the connection.
    func isDecided(_ c: Connection, bySeparator id: UUID) -> Bool {
        if let ruleID = c.verdict.matchedRuleID {
            return rule(id: ruleID).flatMap { ruleSeparators.holder(for: $0) }?.id == id
        }
        return c.verdict.matchedBlocklistID.flatMap { ruleSeparators.holder(of: $0)?.id } == id
    }

    func showInMonitor(separator id: UUID) {
        navigate(to: .networkMonitor)
        monitorFocusSeparator = id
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
        let moved = Set(ids).subtracting(ruleSeparators.map(\.id)).filter { !isHeldByState($0) }
        guard !moved.isEmpty, ruleSeparators.first(where: { $0.id == separatorID })?.automatic == nil else { return }
        changeSeparators { separator in
            if separator.id == separatorID {
                separator.members.formUnion(moved)
                separator.excluded?.subtract(moved)
                return
            }
            separator.members.subtract(moved)
            // Taken out of a held group's section: remember it, or the group would bring it straight back.
            if separatorID == nil {
                let held = rules.filter { moved.contains($0.id) && separator.heldGroups.contains($0.groupID) }
                if !held.isEmpty { separator.excluded = (separator.excluded ?? []).union(held.map(\.id)) }
            }
        }
    }

    /// Puts whole rule groups into a separator, or takes them out of every one.
    public func assignGroups(_ ids: some Sequence<UUID>, toSeparator separatorID: UUID?) {
        let moved = Set(ids).intersection(groups.map(\.id))
        guard !moved.isEmpty, ruleSeparators.first(where: { $0.id == separatorID })?.automatic == nil else { return }
        // The group moves as a whole, so earlier choices about its rules one by one are dropped.
        let theirRules = Set(rules.filter { moved.contains($0.groupID) }.map(\.id))
        changeSeparators { separator in
            separator.members.subtract(theirRules)
            separator.excluded?.subtract(theirRules)
            let next = separator.id == separatorID ? separator.heldGroups.union(moved) : separator.heldGroups.subtracting(moved)
            separator.groups = next.isEmpty ? nil : next
        }
    }

    public func setSeparator(_ id: UUID, active: Bool) {
        changeSeparators { separator in
            if separator.id == id { separator.isOff = active ? nil : true }
        }
    }

    /// The rules as they are in force: those in a switched off separator read as off.
    var enforcedRules: [Rule] {
        guard ruleSeparators.contains(where: { !$0.isActive }) else { return rules }
        return rules.map { rule in
            guard ruleSeparators.holder(for: rule)?.isActive == false else { return rule }
            var off = rule
            off.isEnabled = false
            return off
        }
    }

    var enforcedBlocklists: [Blocklist] {
        guard ruleSeparators.contains(where: { !$0.isActive }) else { return blocklists }
        return blocklists.map { list in
            guard ruleSeparators.holder(of: list.id)?.isActive == false else { return list }
            var off = list
            off.isEnabled = false
            return off
        }
    }

    /// What of the separators decides enforcement: nothing while all are on.
    func suspension(of list: [RuleSeparator]) -> [[String]] {
        guard list.contains(where: { !$0.isActive }) else { return [] }
        return list.map { s in
            [s.isActive ? "on" : "off", s.automatic?.rawValue ?? ""] + [s.members, s.heldGroups, s.excluded ?? []].map { $0.map(\.uuidString).sorted().joined(separator: ",") }
        }
    }

    /// For undoing a move, which may have changed what a section holds.
    func restoreSeparators(_ separators: [RuleSeparator]) {
        guard separators != ruleSeparators else { return }
        ruleSeparators = separators
        persistSeparators()
    }

    private func changeSeparators(_ change: (inout RuleSeparator) -> Void) {
        let next = ruleSeparators.map { separator in
            var separator = separator
            change(&separator)
            return separator
        }
        guard next != ruleSeparators else { return }
        joinInOrder(next)
        ruleSeparators = next
        persistSeparators()
    }

    private func persistSeparators() {
        guard let data = try? JSONEncoder().encode(ruleSeparators) else { return }
        persist(.setting(StoreKey.ruleSeparators, String(decoding: data, as: UTF8.self)))
    }
}
