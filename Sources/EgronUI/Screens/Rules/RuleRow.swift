import SwiftUI
import EgronCore

/// Which rules the table shows: all of them or one group.
enum RulesScope: Hashable {
    case all
    case group(UUID)
}

enum ActionFilter: String, CaseIterable, Identifiable {
    case all, allow, deny, ask
    var id: String { rawValue }
    var title: String { self == .all ? "All" : rawValue.capitalized }
    func accepts(_ action: RuleAction) -> Bool {
        switch self {
        case .all: true
        case .allow: action == .allow
        case .deny: action == .deny
        case .ask: action == .ask
        }
    }
}

/// Secondary filters in the toolbar's filter menu.
enum QuickFilter: String, CaseIterable, Identifiable {
    case none, suggestions, disabled, temporary
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "All Rules"
        case .suggestions: "With Tidy Up Suggestions"
        case .disabled: "Turned Off"
        case .temporary: "Temporary (Has an Expiry)"
        }
    }
    var symbolName: String {
        switch self {
        case .none: "list.bullet"
        case .suggestions: "wand.and.sparkles"
        case .disabled: "poweroff"
        case .temporary: "clock"
        }
    }
}

/// One table row: the rule plus precomputed display and sort values.
struct RuleRow: Identifiable {
    let rule: Rule
    let groupName: String
    let groupColor: GroupColor
    let groupIsEnabled: Bool
    let appName: String
    let serverText: String
    let portText: String
    let lifetimeText: String
    let suggestion: RuleSuggestionKind?

    var id: UUID { rule.id }
    var enabledSort: Int { rule.isEnabled ? 1 : 0 }
    var actionSort: String { rule.action.rawValue }
    var directionSort: String { rule.condition.direction.rawValue }
    var matchCount: Int { rule.matchCount }
    var lastMatchedSort: Date { rule.lastMatchedAt ?? .distantPast }
    /// True when the rule is switched on but its group is off, so it is not in force.
    var isInert: Bool { !rule.isEnabled || !groupIsEnabled }

    func matches(search query: String) -> Bool {
        let fields = [rule.name, rule.notes, appName, serverText, portText, groupName, lifetimeText,
                      rule.condition.server.kindTitle, rule.action.title, suggestion?.tag ?? ""]
        return fields.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

extension AppModel {
    /// Every rule in manual order (group order, then each group's own order), with display values.
    func ruleRows(suggestions: [UUID: RuleSuggestionKind]) -> [RuleRow] {
        let orderedGroups = groups.sorted { $0.sortOrder != $1.sortOrder ? $0.sortOrder < $1.sortOrder : $0.name < $1.name }
        var ordered: [Rule] = orderedGroups.flatMap { rules(in: $0) }
        let known = Set(ordered.map(\.id))
        ordered += rules.filter { !known.contains($0.id) }
        let byID = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ordered.map { r in
            let g = byID[r.groupID]
            return RuleRow(rule: r, groupName: g?.name ?? "No group", groupColor: g?.color ?? .gray, groupIsEnabled: g?.isEnabled ?? false,
                           appName: RuleText.appName(r.condition.app, appGroups: appGroups),
                           serverText: r.condition.server.phrase, portText: RuleText.port(r.condition),
                           lifetimeText: r.lifetime.title, suggestion: suggestions[r.id])
        }
    }

    var suggestionKinds: [UUID: RuleSuggestionKind] {
        Dictionary(ruleSuggestions.map { ($0.ruleID, $0.kind) }, uniquingKeysWith: { a, _ in a })
    }
}
