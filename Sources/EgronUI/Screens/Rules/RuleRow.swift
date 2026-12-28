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
    var title: String { if case .new = self { String(localized: "New Rule Group") } else { String(localized: "Rename Group") } }
    var confirmTitle: String { if case .new = self { String(localized: "Create") } else { String(localized: "Rename") } }
}

enum ActionFilter: String, CaseIterable, Identifiable {
    case all, allow, deny, ask
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: String(localized: "All", comment: "A filter: rules with any action.")
        case .allow: RuleAction.allow.localizedTitle
        case .deny: RuleAction.deny.localizedTitle
        case .ask: RuleAction.ask.localizedTitle
        }
    }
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
        case .none: String(localized: "All Rules")
        case .suggestions: String(localized: "With Tidy Up Suggestions")
        case .disabled: String(localized: "Turned Off")
        case .temporary: String(localized: "Temporary (Has an Expiry)")
        case .scheduled: String(localized: "Scheduled")
        case .priority: String(localized: "Priority Rules")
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
    let stats: RuleStats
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
    var matchCount: Int { stats.count }
    var lastMatchedSort: Date { stats.lastMatch ?? .distantPast }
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
                      rule.condition.server.localizedKindTitle, rule.action.localizedTitle, suggestion?.localizedTag ?? "",
                      rule.schedule.map { RuleText.schedule($0) } ?? ""]
        if fields.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        guard case .country(let codes) = rule.condition.server else { return false }
        return CountryNames.names(codes).contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

extension AppModel {
    /// Every rule in manual order (group order, then each group's own order), with display values.
    func ruleRows(suggestions: [UUID: RuleSuggestionKind]) -> [RuleRow] {
        // Read the observed inputs even on a cache hit. Live counters are read from row.stats.
        _ = (rules, groups, appGroups)
        if let cached = rowCache, cached.revision == analysisRevision, cached.suggestions == suggestions {
            return cached.rows
        }
        let orderedGroups = groups.sorted { $0.sortOrder != $1.sortOrder ? $0.sortOrder < $1.sortOrder : $0.name < $1.name }
        let byID = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let buckets = Dictionary(grouping: rules, by: \.groupID)
        var ordered = orderedGroups.flatMap { group in
            buckets[group.id, default: []].sorted {
                $0.sortOrder != $1.sortOrder ? $0.sortOrder < $1.sortOrder : $0.createdAt < $1.createdAt
            }
        }
        ordered += rules.filter { byID[$0.groupID] == nil }
        let rows = ordered.map { r in
            let g = byID[r.groupID]
            return RuleRow(rule: r, stats: stats(for: r), groupName: g?.name ?? String(localized: "No group"), groupColor: g?.color ?? .gray, groupIsEnabled: g?.isEnabled ?? false,
                           appName: RuleText.appName(r.condition.app, appGroups: appGroups),
                           serverText: r.condition.server.localizedPhrase, portText: RuleText.port(r.condition),
                           lifetimeText: r.lifetime.localizedTitle, suggestion: suggestions[r.id])
        }
        rowCache = (analysisRevision, suggestions, rows)
        return rows
    }

    var suggestionKinds: [UUID: RuleSuggestionKind] {
        _ = ruleSuggestions
        return analysisCache.byRule
    }
}
