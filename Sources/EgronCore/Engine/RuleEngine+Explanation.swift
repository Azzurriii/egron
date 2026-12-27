import Foundation

extension RuleEngine {
    /// Evaluate once, then ask the same engine what would decide the flow without the
    /// winning rule or list entry. Defaults and unconditional decisions have no runner-up.
    public func explain(_ request: ConnectionRequest, now: Date) -> (verdict: Verdict, next: Verdict?) {
        let verdict = evaluate(request, now: now)
        var remaining = configuration
        var fallback: RuleEngine
        switch verdict.source {
        case .rule(let id):
            remaining.rules.removeAll { $0.id == id }
            fallback = RuleEngine(remaining, reusing: self, countryOf: countryOf)
        case .blocklist(let id, let entry):
            guard let index = remaining.blocklists.firstIndex(where: { $0.id == id }) else { return (verdict, nil) }
            remaining.blocklists[index].entries.removeAll { $0.value == entry }
            // The copy still has the original version. Rebuild to reveal overlapping entries.
            fallback = RuleEngine(remaining, countryOf: countryOf)
        default:
            return (verdict, nil)
        }
        fallback.timeZone = timeZone
        return (verdict, fallback.evaluate(request, now: now))
    }
}
