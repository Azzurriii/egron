import Foundation
import EgronCore

// MARK: - Keeping stored flows' verdicts in step with the configuration

extension AppModel {
    /// A flow's recorded verdict is what was decided when it happened. When the configuration changes (a rule,
    /// a group, a blocklist, the mode or the profile), the verdict shown for stored flows is re-evaluated with the
    /// injected evaluator so the lists agree with the rules. Called after every configuration change; changes
    /// made in the same turn of the main loop are coalesced into one pass, which runs off the main thread.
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

    /// Re-evaluates one flow right away (the flow the user just decided), so the control that was clicked shows the
    /// new verdict at once instead of after the coalesced pass.
    func reevaluateVerdictNow(ofFlow id: String) {
        guard let c = flows[id], c.verdict.isReevaluable, var verdict = evaluate(ConnectionRequest(app: c.app, endpoint: c.endpoint, direction: c.direction, interface: c.interface)),
              verdict.source != .filterDisabled else { return }
        if verdict.action == .ask {
            guard c.verdict.isExplicit else { return }
            verdict = Verdict(action: c.verdict.action, source: .modeDefault(mode), reason: "No rule applies now, the earlier decision stands")
        }
        guard verdict != c.verdict else { return }
        flows[id]?.verdict = verdict
        flowChanged(id, listedAt: c.lastSeen)
        refreshConnections()
    }

    /// Waits until any scheduled re-evaluation has been applied. For tests and orderly shutdown.
    func settleVerdicts() async {
        while let task = reevaluation { await task.value }
    }

    private nonisolated struct FlowSnapshot: Sendable {
        var id: String
        var request: ConnectionRequest
        var verdict: Verdict
    }

    /// One pass: evaluates every stored flow against the current configuration and applies the changes.
    /// Kept as recorded: one-time decisions, flows that were only observed (never filtered), and every flow while the filter is off (switching it off must not
    /// rewrite history). When no rule decides a flow any more (the evaluator would ask), the flow keeps its action
    /// but is no longer attributed to the rule or blocklist that is gone.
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
            snapshot.compactMap { item in
                var v = evaluator.evaluate(item.request, configuration: configuration, now: now)
                if v.source == .filterDisabled { return nil }
                if v.action == .ask {
                    // Nothing decides this flow any more (Alert mode would ask). A record is never "undecided": keep what
                    // happened, but stop attributing it to a rule or blocklist that no longer applies.
                    guard item.verdict.isExplicit else { return nil }
                    v = Verdict(action: item.verdict.action, source: .modeDefault(configuration.mode),
                                reason: "No rule applies now, the earlier decision stands")
                }
                return v == item.verdict ? nil : (item.id, item.verdict, v)
            }
        }.value
        // The configuration changed again while this pass ran: a newer pass follows, drop this one.
        guard !verdictsStale else { return }
        var applied = false
        for change in changes {
            // A fresh event for the flow (new verdict from the backend) wins over this pass.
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
    /// One-time answers and flows that were only observed (monitoring-only: nothing was allowed or denied) are history
    /// that no rule can change.
    var isReevaluable: Bool {
        switch source {
        case .oneTimeDecision, .filterDisabled: false
        default: true
        }
    }
}
