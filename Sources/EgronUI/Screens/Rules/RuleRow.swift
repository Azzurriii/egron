import SwiftUI
import EgronCore

enum RulesScope: Hashable {
    case all
    case group(UUID)
}

enum RuleGroupPrompt: Identifiable {
    case new
    case rename(RuleGroup)
    var id: String {
        switch self { case .new: "new"; case .rename(let g): g.id.uuidString }
    }
    var title: String { if case .new = self { "New Rule Group" } else { "Rename Group" } }
    var confirmTitle: String { if case .new = self { "Create" } else { "Rename" } }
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

enum QuickFilter: String, CaseIterable, Identifiable {
    case none, suggestions, disabled, temporary, scheduled, priority
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "All Rules"
        case .suggestions: "With Tidy Up Suggestions"
        case .disabled: "Turned Off"
        case .temporary: "Temporary (Has an Expiry)"
        case .scheduled: "Scheduled"
        case .priority: "Priority Rules"
        }
    }
    var symbolName: String {
        switch self {
        case .none: "list.bullet"
        case .suggestions: "wand.and.sparkles"
        case .disabled: "poweroff"
        case .temporary: "clock"
        case .scheduled: "calendar.badge.clock"
        case .priority: "arrow.up.to.line"
        }
    }
}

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
    /// Soonest to end first: timed rules by expiry, then Until Quit, Until Logout, Until Restart, then Forever.
    var lifetimeSort: Date {
        switch rule.lifetime {
        case .until(let end): end
        case .untilQuit: .distantFuture.addingTimeInterval(-3)
        case .untilLogout: .distantFuture.addingTimeInterval(-2)
        case .untilRestart: .distantFuture.addingTimeInterval(-1)
        case .forever: .distantFuture
        }
    }
    /// True when the rule is switched on but its group is off, so it is not in force.
    var isInert: Bool { !rule.isEnabled || !groupIsEnabled }

    func matches(search query: String) -> Bool {
        let fields = [rule.name, rule.notes, appName, serverText, portText, groupName, lifetimeText,
                      rule.condition.server.kindTitle, rule.action.title, suggestion?.tag ?? "",
                      rule.schedule.map { RuleText.schedule($0) } ?? ""]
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
