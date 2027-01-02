import Foundation
import EgronCore

/// Pausing protection, recovering from blocked connections, priority rules, and rules pinned to a program's code.
extension AppModel {
    public func setLockdown(_ on: Bool) {
        guard on != lockdown, !on || (filterEnabled && status.isFiltering) else { return }
        // Never show Lockdown on when the filter was not told.
        if let databaseError { lastError = databaseError; return }
        lockdown = on
        persist(.setting(StoreKey.lockdown, on ? "1" : "0"))
        if on { clearPause() }
        pushConfiguration()
    }

    // MARK: - Pause

    /// Allows every connection for `duration`, or until the Mac restarts when `nil`. The filter extension ends the
    /// pause on time by itself; connections are still logged.
    public func pauseProtection(for duration: TimeInterval?) {
        if let databaseError { lastError = databaseError; return }
        guard !lockdown else { return }
        let p = FilterPause(until: duration.map { clock().addingTimeInterval($0) })
        pause = p
        if let data = try? JSONEncoder().encode(p) { persist(.setting(StoreKey.pause, String(decoding: data, as: UTF8.self))) }
        schedulePauseExpiry()
        pushConfiguration()
    }

    public func resumeProtection() {
        if let databaseError { lastError = databaseError; return }
        guard pause != nil else { return }
        clearPause()
        pushConfiguration()
    }

    private func clearPause() {
        pauseExpiry?.cancel()
        pauseExpiry = nil
        guard pause != nil else { return }
        pause = nil
        persist(.setting(StoreKey.pause, ""))
    }

    func schedulePauseExpiry() {
        pauseExpiry?.cancel()
        guard let until = pause?.until else { pauseExpiry = nil; return }
        pauseExpiry = Task { [weak self] in
            let wait = until.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, let self, self.pause?.until == until else { return }
            self.resumeProtection()
        }
    }

    // MARK: - What Was Blocked

    /// Denied connections seen in the last `window` seconds, newest first.
    public func recentlyBlocked(within window: TimeInterval = 3600) -> [Connection] {
        let since = clock().addingTimeInterval(-window)
        return connections.filter { $0.isDenied && $0.lastSeen >= since }
    }

    /// Allows the app to reach the connection's server on any port, reusing an allow rule that already says so. The
    /// rule is made a priority rule only when an ordinary one would still be overridden (a priority deny, or a deny
    /// rule for the same app and server). Returns the rule and whether it was made here.
    @discardableResult
    public func allowBlocked(_ c: Connection) -> Rule? { allowBlockedConnection(c)?.rule }

    private func allowBlockedConnection(_ c: Connection) -> (rule: Rule, isNew: Bool)? {
        guard !lockdown else { return nil }
        let server: ServerMatcher = c.endpoint.host.map { .host($0) } ?? CIDR(c.endpoint.ip).map { .cidr($0) } ?? .any
        let condition = RuleCondition(app: .app(c.app.ref()), server: server, port: .any, transport: .any,
                                      direction: c.direction == .incoming ? .incoming : .outgoing)
        var rule: Rule
        var isNew = false
        if var existing = rules.first(where: { !isSubscribed($0) && $0.action == .allow && $0.condition == condition && $0.lifetime == .forever }) {
            if !existing.isEnabled { existing.isEnabled = true; updateRule(existing) }
            rule = existing
        } else {
            guard let g = defaultGroup else { fail(String(localized: "No rule group"), String(localized: "Create a rule group first.")); return nil }
            guard let added = addRule(Rule(action: .allow, condition: condition, createdAt: clock(), groupID: g.id)) else { return nil }
            rule = added
            isNew = true
        }
        let request = ConnectionRequest(app: c.app, endpoint: c.endpoint, direction: c.direction, interface: c.interface)
        if !rule.isPriority, evaluateIgnoringPause(request)?.action != .allow {
            rule.isPriority = true
            updateRule(rule)
        }
        // Recorded as what the rules decide now, even while paused (the pause would otherwise hide the change).
        if let verdict = evaluateIgnoringPause(request), verdict.action == .allow, var flow = flows[c.id], flow.verdict != verdict {
            flow.verdict = verdict
            flows[c.id] = flow
            flowChanged(c.id, listedAt: flow.lastSeen)
            refreshConnections()
        }
        return (rule, isNew)
    }

    /// What the rules decide for a request, as if protection were not paused.
    func evaluateIgnoringPause(_ request: ConnectionRequest) -> Verdict? {
        var configuration = engineConfiguration
        configuration.pause = nil
        return evaluator?.evaluate(request, configuration: configuration, now: clock())
    }

    /// Allows every listed connection; returns the rules made here (not reused ones), for undo.
    @discardableResult
    public func allowAllBlocked(_ list: [Connection]) -> [UUID] {
        var made: [UUID] = []
        for c in list where flows[c.id]?.isDenied ?? c.isDenied {
            if let result = allowBlockedConnection(c), result.isNew { made.append(result.rule.id) }
        }
        return made
    }

    /// Undoes `allowAllBlocked`.
    public func removeRules(_ ids: [UUID]) {
        for id in ids { _ = deleteRule(id) }
    }

    // MARK: - Priority

    public func setRulePriority(_ id: UUID, _ isPriority: Bool) {
        guard var r = rule(id: id), r.isPriority != isPriority else { return }
        r.isPriority = isPriority
        updateRule(r)
    }

    // MARK: - Programs pinned by path

    /// Rules for this path, pinned to code other than what `app` runs.
    public func changedProgramRules(for app: AppIdentity) -> [Rule] {
        rules.filter { if case .app(let ref) = $0.condition.app { ref.isChangedProgram(app) } else { false } }
    }

    /// Pins `app`'s changed-program rules to the code it runs now (Apple system software to its signing identifier, so
    /// the next update keeps them). Returns the rules changed.
    @discardableResult
    func repinChangedProgramRules(for app: AppIdentity) -> [Rule] {
        guard app.signing.cdhash != nil else { return [] }
        var changed: [Rule] = []
        for var r in changedProgramRules(for: app) {
            guard case .app(var ref) = r.condition.app else { continue }
            ref.pin(to: app.signing)
            r.condition.app = .app(ref)
            updateRule(r)
            changed.append(r)
        }
        return changed
    }

    /// Pins a rule to the program now at its path (Tidy Up's "Update Rule"). Does nothing when that file is not signed.
    public func repinRuleToProgramOnDisk(_ id: UUID) {
        guard var r = rule(id: id), case .app(var ref) = r.condition.app, ref.identifyBy == .path, let path = ref.path else { return }
        let signing = AppIdentityResolver.fileSigning(executablePath: path)
        guard signing.cdhash != nil else { return }
        ref.pin(to: signing)
        r.condition.app = .app(ref)
        updateRule(r)
    }
}

extension AppRef {
    /// Application group members match by path or signature only; pinning is for rules.
    var unpinned: AppRef { var r = self; r.pinnedHash = nil; return r }
}
