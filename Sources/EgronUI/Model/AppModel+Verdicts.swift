import Foundation
import EgronCore

extension AppModel {
    /// Coalesces changes in the same turn of the main loop into one pass that runs off the main thread.
    func scheduleVerdictReevaluation() {
        guard evaluator != nil else { return }
        verdictsStale = true
        guard reevaluation == nil else { return }
        reevaluation = Task { [weak self] in
            while let self, self.verdictsStale {
                self.verdictsStale = false
                await self.reevaluateVerdicts()
            }
            self?.reevaluation = nil
        }
    }

    func reevaluateVerdictNow(ofFlow id: String) {
        guard let c = flows[id], c.verdict.isReevaluable, var verdict = evaluate(ConnectionRequest(app: c.app, endpoint: c.endpoint, direction: c.direction, interface: c.interface)),
              verdict.source != .filterDisabled, verdict.source != .paused else { return }
        if verdict.action == .ask {
            guard c.verdict.isExplicit else { return }
            verdict = Verdict(action: c.verdict.action, source: .modeDefault(mode), reason: "No rule applies now, the earlier decision stands")
        }
        guard verdict != c.verdict else { return }
        flows[id]?.verdict = verdict
        flowChanged(id, listedAt: c.lastSeen)
        refreshConnections()
    }

    func settleVerdicts() async {
        while let task = reevaluation { await task.value }
    }

    private nonisolated struct FlowSnapshot: Sendable {
        var id: String
        var request: ConnectionRequest
        var verdict: Verdict
    }

    /// One-time decisions, observed-only flows and every flow while the filter is off keep their recorded verdict.
    /// A flow no rule decides any more keeps its action but loses its attribution to the deleted rule or blocklist.
    func reevaluateVerdicts() async {
        guard let evaluator else { return }
        let configuration = engineConfiguration
        let now = Date()
        let snapshot = flows.values.compactMap { c -> FlowSnapshot? in
            guard c.verdict.isReevaluable else { return nil }
            return FlowSnapshot(id: c.id, request: ConnectionRequest(app: c.app, endpoint: c.endpoint, direction: c.direction, interface: c.interface),
                                verdict: c.verdict)
        }
        guard !snapshot.isEmpty else { return }
        let changes = await Task.detached(priority: .utility) { () -> [(id: String, old: Verdict, new: Verdict)] in
            let verdicts = evaluator.evaluate(snapshot.map(\.request), configuration: configuration, now: now)
            return zip(snapshot, verdicts).compactMap { item, verdict in
                var v = verdict
                if v.source == .filterDisabled || v.source == .paused { return nil }
                if v.action == .ask {
                    // A record is never "undecided": keep its action, drop attribution to a rule that no longer applies.
                    guard item.verdict.isExplicit else { return nil }
                    v = Verdict(action: item.verdict.action, source: .modeDefault(configuration.mode),
                                reason: "No rule applies now, the earlier decision stands")
                }
                return v == item.verdict ? nil : (item.id, item.verdict, v)
            }
        }.value
        guard !verdictsStale else { return }
        var applied = false
        for change in changes {
            // A newer verdict from the backend wins over this pass.
            guard var c = flows[change.id], c.verdict == change.old else { continue }
            c.verdict = change.new
            flows[change.id] = c
            flowChanged(change.id, listedAt: c.lastSeen)
            applied = true
        }
        if applied { refreshConnections() }
    }
}

private extension Verdict {
    /// One-time answers and observed-only flows are history that no rule can change.
    var isReevaluable: Bool {
        switch source {
        case .oneTimeDecision, .filterDisabled, .paused: false
        default: true
        }
    }
}
