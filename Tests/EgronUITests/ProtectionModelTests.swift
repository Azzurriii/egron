import Foundation
import Testing
import EgronCore
@testable import EgronUI

/// Test inputs only: a tool identified by path, at two builds.
private enum Tool {
    static let built = "1111111111111111111111111111111111111111"
    static let rebuilt = "2222222222222222222222222222222222222222"
    static func app(_ hash: String?) -> AppIdentity {
        AppIdentity(name: "node", path: "/opt/homebrew/bin/node", signing: CodeSigning(kind: .adHoc, cdhash: hash))
    }
}

@MainActor
@Suite("Pause, What Was Blocked and pinned programs") struct ProtectionModelTests {
    private func model(_ store: Store? = nil) throws -> AppModel {
        let m = AppModel(store: try store ?? Store(location: .memory), evaluator: RuleEngineEvaluator())
        m.bootstrapDefaults()
        m.isLoaded = true
        return m
    }

    private func blocked(_ app: AppIdentity, host: String, ip: String, ago: TimeInterval = 30) -> Connection {
        let endpoint = Endpoint(host: host, ip: ip, port: 443, transport: .tcp)
        return Connection(app: app, endpoint: endpoint, state: .blocked, firstSeen: Date().addingTimeInterval(-ago),
                          verdict: Verdict(action: .deny, source: .modeDefault(.silentDeny), reason: "No rule matched: Silent Deny blocks it"))
    }

    @Test func lockdownCancelsPauseAndSurvivesRelaunch() async throws {
        let store = try Store(location: .memory)
        let first = try model(store)
        first.status = .monitoringOnly
        first.setLockdown(true)
        #expect(!first.lockdown)
        first.status = .active
        first.pauseProtection(for: nil)
        first.setLockdown(true)
        first.pauseProtection(for: 600)
        first.setFilterEnabled(false)
        #expect(first.filterEnabled && first.engineConfiguration.lockdown)
        #expect(first.pause == nil && !first.canPauseProtection)
        #expect(first.menuBarStatusText.contains("Lockdown"))
        await first.flushPersistence()
        let again = AppModel(store: store)
        await again.load()
        #expect(again.engineConfiguration.lockdown && again.pause == nil)
        again.setLockdown(false)
        await again.flushPersistence()
        #expect(try await store.setting(StoreKey.lockdown) == "0")
    }

    // MARK: - Pause

    @Test func pausingAllowsEverythingUntilResumed() throws {
        let m = try model()
        m.setMode(.silentDeny)
        let request = ConnectionRequest(app: T.slack, host: "wss.chat.example", ip: "203.0.113.1", port: 443)
        #expect(m.evaluate(request)?.action == .deny)
        m.pauseProtection(for: 600)
        #expect(m.pause?.until != nil && m.engineConfiguration.pause == m.pause)
        #expect(m.evaluate(request)?.source == .paused)
        m.resumeProtection()
        #expect(m.pause == nil && m.engineConfiguration.pause == nil && m.evaluate(request)?.action == .deny)
    }

    @Test func aPauseSurvivesARelaunchUntilItEnds() async throws {
        let store = try Store(location: .memory)
        let first = try model(store)
        first.pauseProtection(for: nil)
        await first.flushPersistence()
        let again = AppModel(store: store)
        await again.load()
        #expect(again.pause?.until == nil && again.pause != nil)
        again.resumeProtection()
        await again.flushPersistence()
        let third = AppModel(store: store)
        await third.load()
        #expect(third.pause == nil)
    }

    // MARK: - Until Restart rules

    /// Saves an "until restart" rule and a boot time, then relaunches on a Mac that booted at `boot`.
    private func relaunch(savedBoot: Date, boot: Date) async throws -> (kept: Bool, saved: String?) {
        let store = try Store(location: .memory)
        let first = try model(store)
        let group = try #require(first.groups.first)
        let rule = try #require(first.addRule(Rule(action: .allow, condition: RuleCondition(), lifetime: .untilRestart, groupID: group.id)))
        await first.flushPersistence()
        try await store.setSetting(StoreKey.bootTime, String(Int(savedBoot.timeIntervalSince1970)))
        let again = AppModel(store: store)
        again.systemBoot = { boot }
        await again.load()
        await again.flushPersistence()
        return (again.rule(id: rule.id) != nil, try await store.setting(StoreKey.bootTime))
    }

    @Test func untilRestartRulesSurviveARelaunchAfterSleep() async throws {
        let boot = Date().addingTimeInterval(-86_400)
        // Older builds saved now - systemUptime, which runs late by the time spent asleep.
        let drifted = try await relaunch(savedBoot: boot.addingTimeInterval(5 * 3600), boot: boot)
        #expect(drifted.kept && drifted.saved == String(Int(boot.timeIntervalSince1970)))
        #expect(try await relaunch(savedBoot: boot, boot: boot).kept)
    }

    @Test func untilRestartRulesEndWithARestart() async throws {
        let boot = Date().addingTimeInterval(-600)
        #expect(try await !relaunch(savedBoot: boot.addingTimeInterval(-86_400), boot: boot).kept)
        #expect(try await !relaunch(savedBoot: boot.addingTimeInterval(-300), boot: boot).kept)
    }

    // MARK: - Until Logout rules

    /// Saves an "until logout" rule in login session `savedSession`, then relaunches in `session` on the same boot,
    /// or on a later one when `rebooted`.
    private func relaunch(savedSession: String?, session: String?, rebooted: Bool = false) async throws -> (kept: Bool, saved: String?) {
        let boot = Date().addingTimeInterval(-3600)
        let store = try Store(location: .memory)
        let first = try model(store)
        let group = try #require(first.groups.first)
        let rule = try #require(first.addRule(Rule(action: .allow, condition: RuleCondition(), lifetime: .untilLogout, groupID: group.id)))
        await first.flushPersistence()
        try await store.setSetting(StoreKey.bootTime, String(Int(boot.timeIntervalSince1970) - (rebooted ? 86_400 : 0)))
        if let savedSession { try await store.setSetting(StoreKey.loginSession, savedSession) }
        let again = AppModel(store: store)
        again.systemBoot = { boot }
        again.loginSession = { session }
        await again.load()
        await again.flushPersistence()
        return (again.rule(id: rule.id) != nil, try await store.setting(StoreKey.loginSession))
    }

    @Test func untilLogoutRulesLastTheLoginSession() async throws {
        let same = try await relaunch(savedSession: "100020", session: "100020")
        #expect(same.kept && same.saved == "100020")
        // Unknown now: nothing to compare, so the rule stays and the saved session is not replaced.
        let unknown = try await relaunch(savedSession: "100020", session: nil)
        #expect(unknown.kept && unknown.saved == "100020")
        // The first launch of this version has none saved yet.
        let upgraded = try await relaunch(savedSession: nil, session: "100020")
        #expect(upgraded.kept && upgraded.saved == "100020")
    }

    @Test func untilLogoutRulesEndWithANewLoginOrARestart() async throws {
        let next = try await relaunch(savedSession: "100020", session: "100031")
        #expect(!next.kept && next.saved == "100031")
        // Session identifiers can repeat after a restart.
        #expect(try await !relaunch(savedSession: "100020", session: "100020", rebooted: true).kept)
    }

    @Test func untilLogoutRulesEndWhenTheSessionEnds() async throws {
        let m = try model()
        let group = try #require(m.groups.first)
        let logout = try #require(m.addRule(Rule(action: .allow, condition: RuleCondition(server: .host("a.example")), lifetime: .untilLogout, groupID: group.id)))
        let restart = try #require(m.addRule(Rule(action: .allow, condition: RuleCondition(server: .host("b.example")), lifetime: .untilRestart, groupID: group.id)))
        await m.sessionWillEnd()
        #expect(m.rule(id: logout.id) == nil && m.rule(id: restart.id) != nil)
    }

    // MARK: - What Was Blocked

    @Test func recentlyBlockedListsOnlyDeniedConnectionsFromTheWindow() throws {
        let m = try model()
        m.handle(.opened(blocked(T.slack, host: "a.chat.example", ip: "203.0.113.1")))
        m.handle(.opened(blocked(T.slack, host: "b.chat.example", ip: "203.0.113.2", ago: 7200)))
        m.handle(.opened(T.flow(T.browser, host: "www.site.example", ip: "203.0.113.3")))
        m.refreshConnections()
        #expect(m.recentlyBlocked().map(\.endpoint.displayHost) == ["a.chat.example"])
    }

    @Test func allowingABlockedConnectionMakesAnOrdinaryRuleWhenThatIsEnough() throws {
        let m = try model()
        m.setMode(.silentDeny)
        let c = blocked(T.slack, host: "a.chat.example", ip: "203.0.113.1")
        m.handle(.opened(c))
        let rule = try #require(m.allowBlocked(c))
        #expect(!rule.isPriority && rule.condition.server == .host("a.chat.example") && rule.condition.port == .any)
        #expect(m.evaluate(ConnectionRequest(app: c.app, endpoint: c.endpoint))?.action == .allow)
    }

    @Test func allowingOverAnEqualDenyMakesAPriorityRule() throws {
        let m = try model()
        let c = blocked(T.slack, host: "a.chat.example", ip: "203.0.113.1")
        let group = try #require(m.groups.first)
        let deny = try #require(m.addRule(Rule(action: .deny, condition: RuleCondition(app: .app(T.slack.ref()), server: .host("a.chat.example")), groupID: group.id)))
        m.handle(.opened(c))
        let rule = try #require(m.allowBlocked(c))
        #expect(m.rule(id: rule.id)?.isPriority == true)
        #expect(m.evaluate(ConnectionRequest(app: c.app, endpoint: c.endpoint))?.matchedRuleID == rule.id)
        #expect(m.rule(id: deny.id) != nil)   // the deny rule is kept
    }

    @Test func allowAllCanBeUndone() throws {
        let m = try model()
        m.setMode(.silentDeny)
        let list = [blocked(T.slack, host: "a.chat.example", ip: "203.0.113.1"), blocked(T.browser, host: "b.site.example", ip: "203.0.113.2")]
        for c in list { m.handle(.opened(c)) }
        let before = m.rules.count
        let made = m.allowAllBlocked(list)
        #expect(made.count == 2 && m.rules.count == before + 2)
        m.removeRules(made)
        #expect(m.rules.count == before)
    }

    @Test func allowingWhilePausedStillMakesARuleThatWins() throws {
        let m = try model()
        let c = blocked(T.slack, host: "a.chat.example", ip: "203.0.113.1")
        let group = try #require(m.groups.first)
        m.addRule(Rule(action: .deny, condition: RuleCondition(app: .app(T.slack.ref()), server: .host("a.chat.example")), groupID: group.id))
        m.handle(.opened(c))
        m.pauseProtection(for: 600)
        let rule = try #require(m.allowBlocked(c))
        #expect(m.rule(id: rule.id)?.isPriority == true)
        m.refreshConnections()
        #expect(m.recentlyBlocked().isEmpty)
        #expect(m.allowBlocked(c)?.id == rule.id && m.rules.filter { $0.action == .allow }.count == 1)
    }

    @Test func allowAllMakesOneRulePerAppAndServer() throws {
        let m = try model()
        m.setMode(.silentDeny)
        let tcp = blocked(T.slack, host: "a.chat.example", ip: "203.0.113.1")
        let quic = Connection(app: T.slack, endpoint: Endpoint(host: "a.chat.example", ip: "203.0.113.1", port: 443, transport: .quic),
                              state: .blocked, verdict: tcp.verdict)
        for c in [tcp, quic] { m.handle(.opened(c)) }
        let made = m.allowAllBlocked([tcp, quic])
        #expect(made.count == 1 && m.rules.filter { $0.action == .allow }.count == 1)
    }

    // MARK: - Priority and pinned programs

    @Test func priorityCanBeSetAndCleared() throws {
        let m = try model()
        let group = try #require(m.groups.first)
        let rule = try #require(m.addRule(Rule(action: .allow, condition: RuleCondition(), groupID: group.id)))
        m.setRulePriority(rule.id, true)
        #expect(m.rule(id: rule.id)?.isPriority == true && m.engineConfiguration.rules.first { $0.id == rule.id }?.isPriority == true)
        m.setRulePriority(rule.id, false)
        #expect(m.rule(id: rule.id)?.isPriority == false)
    }

    @Test func allowingAChangedProgramMovesItsRulesToTheNewBuild() async throws {
        let m = try model()
        m.setMode(.silentDeny)
        let group = try #require(m.groups.first)
        let rule = try #require(m.addRule(Rule(action: .allow, condition: RuleCondition(app: .app(Tool.app(Tool.built).ref())), groupID: group.id)))
        let alert = PendingAlert(app: Tool.app(Tool.rebuilt), endpoint: Endpoint(host: "registry.example", ip: "203.0.113.9", port: 443, transport: .tcp))
        #expect(m.changedProgramRules(for: alert.app).map(\.id) == [rule.id])
        let count = m.rules.count
        await m.resolveAlert(alert, decision: AlertDecision(action: .allow, serverScope: .host, remember: .forever))
        #expect(m.rules.count == count)   // the moved rule decides it, so no new rule
        guard case .app(let ref) = m.rule(id: rule.id)?.condition.app else { Issue.record("rule lost its app"); return }
        #expect(ref.pinnedHash == Tool.rebuilt && m.changedProgramRules(for: alert.app).isEmpty)
    }

    @Test func allowingAChangedAppleProgramPinsItsRuleToTheSigningIdentity() async throws {
        let m = try model()
        m.setMode(.silentDeny)
        let group = try #require(m.groups.first)
        let path = "/System/Volumes/Preboot/Cryptexes/App/usr/libexec/PasswordBreachAgent"
        func agent(_ hash: String) -> AppIdentity {
            AppIdentity(name: "PasswordBreachAgent", path: path,
                        signing: CodeSigning(kind: .appleSystem, cdhash: hash, identifier: "com.apple.PasswordBreachAgent"))
        }
        // A rule made before Apple programs were pinned by signing identity.
        let old = AppRef(name: "PasswordBreachAgent", path: path, identifyBy: .path, pinnedHash: Tool.built)
        let rule = try #require(m.addRule(Rule(action: .allow, condition: RuleCondition(app: .app(old)), groupID: group.id)))
        let alert = PendingAlert(app: agent(Tool.rebuilt), endpoint: Endpoint(host: "registry.example", ip: "203.0.113.9", port: 443, transport: .tcp))
        let count = m.rules.count
        await m.resolveAlert(alert, decision: AlertDecision(action: .allow, serverScope: .host, remember: .forever))
        #expect(m.rules.count == count)
        guard case .app(let ref) = m.rule(id: rule.id)?.condition.app else { Issue.record("rule lost its app"); return }
        #expect(ref.pinnedHash == nil && ref.appleSigningID == "com.apple.PasswordBreachAgent")
        #expect(m.evaluate(ConnectionRequest(app: agent("3333333333333333333333333333333333333333"), endpoint: alert.endpoint))?.matchedRuleID == rule.id)
    }

    @Test func onLoadRulesPinnedToTheCurrentAppleBuildMoveToItsSigningIdentity() async throws {
        let m = try model()
        let group = try #require(m.groups.first)
        let apple = CodeSigning(kind: .appleSystem, cdhash: Tool.built, identifier: "com.apple.true")
        let current = try #require(m.addRule(Rule(action: .allow, condition: RuleCondition(app: .app(
            AppRef(name: "true", path: "/usr/bin/true", identifyBy: .path, pinnedHash: Tool.built))), groupID: group.id)))
        let stale = try #require(m.addRule(Rule(action: .deny, condition: RuleCondition(app: .app(
            AppRef(name: "true", path: "/usr/bin/true", identifyBy: .path, pinnedHash: Tool.rebuilt))), groupID: group.id)))
        let tool = try #require(m.addRule(Rule(action: .allow, condition: RuleCondition(app: .app(Tool.app(Tool.built).ref())), groupID: group.id)))
        await m.pinAppleProgramsBySigningID { $0 == "/usr/bin/true" ? apple : CodeSigning(kind: .adHoc, cdhash: Tool.built) }
        func ref(_ id: UUID) -> AppRef? { if case .app(let r) = m.rule(id: id)?.condition.app { r } else { nil } }
        #expect(ref(current.id)?.appleSigningID == "com.apple.true" && ref(current.id)?.pinnedHash == nil)
        #expect(ref(stale.id)?.pinnedHash == Tool.rebuilt && ref(stale.id)?.appleSigningID == nil)   // not the build on disk
        #expect(ref(tool.id)?.pinnedHash == Tool.built && ref(tool.id)?.appleSigningID == nil)       // not Apple software
    }

    @Test func updateRuleMovesAnAppleProgramToItsSigningIdentity() throws {
        let m = try model()
        let group = try #require(m.groups.first)
        let rule = try #require(m.addRule(Rule(action: .allow, condition: RuleCondition(app: .app(
            AppRef(name: "true", path: "/usr/bin/true", identifyBy: .path, pinnedHash: Tool.built))), groupID: group.id)))
        m.repinRuleToProgramOnDisk(rule.id)
        guard case .app(let ref) = m.rule(id: rule.id)?.condition.app else { Issue.record("rule lost its app"); return }
        #expect(ref.appleSigningID == "com.apple.true" && ref.pinnedHash == nil)
    }

    @Test func denyingAChangedProgramKeepsTheOldPin() async throws {
        let m = try model()
        let group = try #require(m.groups.first)
        let rule = try #require(m.addRule(Rule(action: .allow, condition: RuleCondition(app: .app(Tool.app(Tool.built).ref())), groupID: group.id)))
        let alert = PendingAlert(app: Tool.app(Tool.rebuilt), endpoint: Endpoint(host: "registry.example", ip: "203.0.113.9", port: 443, transport: .tcp))
        await m.resolveAlert(alert, decision: AlertDecision(action: .deny, serverScope: .host, remember: .forever))
        guard case .app(let ref) = m.rule(id: rule.id)?.condition.app else { Issue.record("rule lost its app"); return }
        #expect(ref.pinnedHash == Tool.built)
        #expect(m.evaluate(ConnectionRequest(app: alert.app, endpoint: alert.endpoint))?.action == .deny)
    }

    @Test func applicationGroupMembersAreNeverPinned() throws {
        let m = try model()
        let group = m.addAppGroup(name: "Tools", members: [Tool.app(Tool.built).ref()])
        #expect(group.members.allSatisfy { $0.pinnedHash == nil })
        var edited = group
        edited.members.append(Tool.app(Tool.rebuilt).ref())
        m.updateAppGroup(edited)
        #expect(m.appGroups.first { $0.id == group.id }?.members.allSatisfy { $0.pinnedHash == nil } == true)
    }

    @Test func theRuleEditorPinsPathRulesUnlessUpdatesAreAllowed() throws {
        let group = UUID()
        var unpinned = Tool.app(Tool.built).ref()
        unpinned.pinnedHash = nil
        var draft = RuleDraft(rule: Rule(action: .allow, condition: RuleCondition(), groupID: group))
        draft.fileSigning = { _ in CodeSigning(kind: .adHoc, cdhash: Tool.rebuilt) }
        draft.appKind = .app
        draft.appRef = unpinned
        draft.isPriority = true
        guard case .success(let pinned) = draft.build(), case .app(let ref) = pinned.condition.app else { Issue.record("draft did not build"); return }
        #expect(ref.pinnedHash == Tool.rebuilt && pinned.isPriority)

        var reopened = RuleDraft(rule: pinned)
        #expect(!reopened.allowUpdatesAtPath && reopened.isPriority)
        reopened.allowUpdatesAtPath = true
        guard case .success(let any) = reopened.build(), case .app(let anyRef) = any.condition.app else { Issue.record("draft did not build"); return }
        #expect(anyRef.pinnedHash == nil)
    }
}
