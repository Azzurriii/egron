import Foundation
import EgronCore

/// Connections that no rule or blocklist decides: the ones Silent Allow let through, and everything observed
/// without a filter that still needs a rule. Worked out from the current rules, never from the recorded verdict,
/// which for an observed connection only says that it was not filtered.
extension AppModel {
    /// The ids in `list` that are still waiting for a rule. A one-time answer counts as a decision.
    public func undecidedIDs(among list: some Sequence<Connection>) -> Set<String> {
        guard let evaluator else { return [] }
        let configuration = rulesAsWritten
        let now = clock()
        let fingerprint = configuration.fingerprint
        // Rules expire and programs change, so answers are kept only for a short time.
        if undecidedCache.fingerprint != fingerprint || now.timeIntervalSince(undecidedCache.computedAt) > 30 {
            undecidedCache = UndecidedCache(fingerprint: fingerprint, computedAt: now)
        }
        var ids = Set<String>()
        // Compiled once for the whole list: asking the evaluator would fingerprint the configuration for every row.
        var engine: RuleEngine?
        for c in list where c.verdict.source != .oneTimeDecision {
            if let known = undecidedCache.byID[c.id] {
                if known { ids.insert(c.id) }
                continue
            }
            let request = ConnectionRequest(app: c.app, endpoint: c.endpoint, direction: c.direction, interface: c.interface)
            if engine == nil { engine = (evaluator as? CachedRuleEvaluator)?.engine(for: configuration) }
            let verdict = engine?.evaluate(request, now: now) ?? evaluator.evaluate(request, configuration: configuration, now: now)
            let isUndecided = switch verdict.source {
            case .modeDefault, .incomingDefault: true
            default: false
            }
            undecidedCache.byID[c.id] = isUndecided
            if isUndecided { ids.insert(c.id) }
        }
        return ids
    }

    /// What the rules say, not what is enforced right now.
    private var rulesAsWritten: RuleEngine.Configuration {
        var configuration = engineConfiguration
        configuration.filterEnabled = true
        configuration.monitorOnly = false
        configuration.pause = nil
        configuration.lockdown = false
        return configuration
    }

    /// The rule that decides this connection under the current rules, whatever was recorded for it.
    public func decidingRule(for c: Connection) -> Rule? {
        let request = ConnectionRequest(app: c.app, endpoint: c.endpoint, direction: c.direction, interface: c.interface)
        return evaluator?.evaluate(request, configuration: rulesAsWritten, now: clock()).matchedRuleID.flatMap { rule(id: $0) }
    }

    /// Opens the Rules screen with this rule selected and in view.
    public func showRule(_ id: UUID) {
        rulesScope = .all
        navigate(to: .rules)
        selectedRuleID = id
    }

    /// The one-click answer for an undecided connection: a permanent rule with the scope alerts use.
    /// Returns nil, and makes nothing, when a rule or blocklist already decides the connection.
    @discardableResult
    public func decideUndecided(_ action: RuleAction, for c: Connection) -> Rule? {
        guard undecidedIDs(among: [c]).contains(c.id) else { return nil }
        guard let g = defaultGroup else { fail("No rule group", "Create a rule group first."); return nil }
        guard let rule = connectionRule(action, for: c, groupID: g.id), let added = addRule(rule) else { return nil }
        ensureDecides(added, for: ConnectionRequest(app: c.app, endpoint: c.endpoint, direction: c.direction, interface: c.interface))
        reevaluateVerdictNow(ofFlow: c.id)
        return added
    }

    /// The rule an alert for this connection would make: the default scope, its port and protocol.
    func connectionRule(_ action: RuleAction, for c: Connection, groupID: UUID) -> Rule? {
        let alert = PendingAlert(app: c.app, endpoint: c.endpoint, direction: c.direction, interface: c.interface, pid: c.pid)
        let decision = AlertDecision(action: action, serverScope: settings.defaultAlertScope, portScope: .one, remember: .forever)
        return decision.makeRule(for: alert, groupID: groupID, now: clock())
    }
}
