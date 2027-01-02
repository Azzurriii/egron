import Foundation
import CoreLocation
import Testing
import EgronCore
@testable import EgronUI

/// A backend that only records what the model tells it. It produces no events.
private final class RecordingBackend: FilterBackend, @unchecked Sendable {
    let id = "recording"
    let statusStream: AsyncStream<FilterStatus>
    let connectionEvents: AsyncStream<ConnectionEvent>
    let trafficSamples: AsyncStream<TrafficSampleEvent>
    let pendingAlerts: AsyncStream<PendingAlert>
    private let lock = NSLock()
    private var _resolved: [(alert: PendingAlert, decision: AlertDecision)] = []

    init() {
        statusStream = AsyncStream.makeStream(of: FilterStatus.self).stream
        connectionEvents = AsyncStream.makeStream(of: ConnectionEvent.self).stream
        trafficSamples = AsyncStream.makeStream(of: TrafficSampleEvent.self).stream
        pendingAlerts = AsyncStream.makeStream(of: PendingAlert.self).stream
    }

    var resolved: [(alert: PendingAlert, decision: AlertDecision)] { lock.withLock { _resolved } }
    func start() async {}
    func stop() async {}
    func apply(configuration: FilterConfiguration) async {}
    func setEnabled(_ enabled: Bool) async {}
    func resolve(alert: PendingAlert, decision: AlertDecision) async { lock.withLock { _resolved.append((alert, decision)) } }
}

private final class FakeLoginItem: LoginItemControlling {
    var status: LoginItemStatus = .disabled
    var failure: Error?
    func setEnabled(_ enabled: Bool) throws {
        if let failure { throw failure }
        status = enabled ? .enabled : .disabled
    }
    func openSystemSettings() {}
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func bump() { lock.withLock { n += 1 } }
}

/// A model with a real rule evaluator, so stored flows can be re-evaluated.
@MainActor private func evaluatingModel(backend: (any FilterBackend)? = nil, alertQueue: (any AlertQueueing)? = nil) throws -> AppModel {
    let m = AppModel(store: try Store(location: .memory), backend: backend, evaluator: RuleEngineEvaluator(), alertQueue: alertQueue)
    m.bootstrapDefaults()
    m.isLoaded = true
    return m
}

@MainActor
@Suite("Integration") struct IntegrationTests {
    // MARK: - Navigation

    @Test func navigateWithSearchKeepsTheTermAndPlainNavigationClearsIt() {
        let m = AppModel.preview
        m.searchText = "stale"
        m.navigate(to: .networkMonitor, search: "wss.chat.example")
        #expect(m.route == .networkMonitor && m.searchText == "wss.chat.example")
        m.select(.rules)
        #expect(m.route == .rules && m.searchText == "")
        m.searchText = "x"
        m.select(.rules)
        #expect(m.searchText == "x")
        m.navigate(to: .traffic)
        #expect(m.searchText == "")
        m.monitorFilter.decision = .denied
        m.navigate(to: .networkMonitor, search: "slack")   // a drill-down is not hidden by an old filter
        #expect(!m.monitorFilter.isActive)
    }

    @Test func showInMonitorSelectsTheFlowAndFiltersByHost() {
        let m = T.model()
        let c = m.connections.first { $0.endpoint.host == "www.site.example" }!
        m.monitorFilter.decision = .denied
        m.showInMonitor(c)
        #expect(m.route == .networkMonitor && m.selectedConnectionID == c.id && m.searchText == "www.site.example" && !m.monitorFilter.isActive)
    }

    @Test func showDeniedOpensTheMonitorFilteredToDenied() {
        let m = T.model()
        m.searchText = "leftover"
        m.route = .rules
        m.showDeniedInMonitor()
        #expect(m.route == .networkMonitor && m.searchText == "" && m.monitorFilter.decision == .denied)
        m.monitorRange = .h24
        #expect(m.connectionsInRange(m.monitorRange).filter(m.monitorFilter.accepts).map(\.endpoint.host) == ["ads.tracker.example"])
    }

    // MARK: - Verdicts follow the configuration

    @Test func decidingAServerChangesItsVerdictAtOnceAndTheAppsOthersInTheBackground() async throws {
        let m = try evaluatingModel()
        m.handle(.opened(T.flow(T.slack, host: "wss.chat.example", ip: "203.0.113.1")))
        m.handle(.opened(T.flow(T.slack, host: "files.chat.example", ip: "203.0.113.2")))
        m.refreshConnections()
        let wss = m.connections.first { $0.endpoint.host == "wss.chat.example" }!
        let rule = m.setDecision(.deny, for: wss)!
        #expect(m.connection(id: wss.id)?.verdict.action == .deny && m.connection(id: wss.id)?.verdict.matchedRuleID == rule.id)
        #expect(m.connections.first { $0.endpoint.host == "files.chat.example" }?.verdict.action == .allow)
        #expect(m.matchedRule(for: m.connection(id: wss.id)!).ruleID == rule.id)

        m.setAppWideDecision(.deny, for: T.slack)
        await m.settleVerdicts()
        #expect(m.connections.allSatisfy { $0.verdict.action == .deny })
        #expect(m.connections.first { $0.endpoint.host == "files.chat.example" }?.verdict.matchedRuleID != nil)
    }

    @Test func removingARuleKeepsTheActionButNotTheAttribution() async throws {
        let m = try evaluatingModel()
        m.handle(.opened(T.flow(T.slack, host: "wss.chat.example", ip: "203.0.113.1")))
        m.refreshConnections()
        let rule = m.setAppWideDecision(.deny, for: T.slack)!
        await m.settleVerdicts()
        #expect(m.connections[0].verdict.matchedRuleID == rule.id)
        m.deleteRule(rule.id)
        await m.settleVerdicts()
        let v = m.connections[0].verdict
        #expect(v.action == .deny && v.matchedRuleID == nil && !v.isExplicit)
        m.setAppWideDecision(.allow, for: T.slack)
        await m.settleVerdicts()
        #expect(m.connections[0].verdict.action == .allow)
        m.setFilterEnabled(false)
        await m.settleVerdicts()
        #expect(m.connections[0].verdict.action == .allow && m.connections[0].verdict.source != .filterDisabled)
    }

    @Test func modeAndProfileChangesReevaluate() async throws {
        let m = try evaluatingModel()
        m.handle(.opened(T.flow(T.browser, host: "www.site.example", ip: "203.0.113.3")))
        m.refreshConnections()
        m.setMode(.silentDeny)
        await m.settleVerdicts()
        #expect(m.connections[0].verdict.action == .deny && m.connections[0].verdict.source == .modeDefault(.silentDeny))
        m.setMode(.silentAllow)
        await m.settleVerdicts()
        #expect(m.connections[0].verdict.action == .allow)
    }

    @Test func withoutAnEvaluatorVerdictsStayAsRecorded() async {
        let m = T.model()
        let before = m.connections.map(\.verdict)
        m.setAppWideDecision(.deny, for: T.slack)
        await m.settleVerdicts()
        #expect(m.connections.map(\.verdict) == before)
    }

    // MARK: - Profiles

    @Test func exactlyOneProfileIsTheFallback() {
        let m = AppModel.preview
        let first = m.profiles[0]
        var other = m.addProfile(name: "Other")
        other.isFallback = true
        m.updateProfile(other)
        #expect(m.profiles.filter(\.isFallback).map(\.name) == ["Other"])
        // Turning the only fallback off is ignored; the fallback moves by choosing another profile.
        other.isFallback = false
        m.updateProfile(other)
        #expect(m.profiles.filter(\.isFallback).map(\.name) == ["Other"])
        var back = m.profiles.first { $0.id == first.id }!
        back.isFallback = true
        m.updateProfile(back)
        #expect(m.profiles.filter(\.isFallback).map(\.name) == ["Default"])
        #expect(m.deletionBlocker(for: m.profiles.first { $0.id == first.id }!) != nil && !m.deleteProfile(first.id))
        #expect(m.deleteProfile(other.id) && m.profiles.count == 1)
    }

    @Test func storedProfilesWithNoOrSeveralFallbacksAreRepaired() {
        let m = AppModel.preview
        var a = m.profiles[0]; a.isFallback = false
        var b = Profile(name: "B", isFallback: false, sortOrder: 1)
        m.profiles = [a, b]
        m.enforceSingleFallback()
        #expect(m.profiles.filter(\.isFallback).map(\.name) == ["Default"])
        a.isFallback = true; b.isFallback = true
        m.profiles = [a, b]
        m.enforceSingleFallback()
        #expect(m.profiles.filter(\.isFallback).map(\.name) == ["Default"])
    }

    @Test func activeProfileModeFollowsProfileEdits() {
        let m = AppModel.preview
        var p = m.activeProfile!
        p.mode = .silentDeny
        m.updateProfile(p)
        #expect(m.mode == .silentDeny)
    }

    @Test func menuBarModeSurvivesProfileSaves() {
        let m = AppModel.preview
        m.setMode(.silentDeny)   // chosen in the menu bar; the profile still says Alert
        m.addGroup(name: "Dev")
        m.setBlocklist(UUID(), enabled: true, in: m.activeProfileID!)
        #expect(m.mode == .silentDeny)
        var p = m.activeProfile!
        p.mode = .silentAllow
        m.updateProfile(p)
        #expect(m.mode == .silentAllow)
    }

    @Test func networkReportsDoNotOverrideAManualChoice() {
        let m = AppModel.preview
        var home = m.addProfile(name: "Home")
        home.wifiNetworks = ["Home-5G"]; home.autoSwitch = true
        m.updateProfile(home)
        let fallback = m.activeProfileID!
        // Launch on an unknown network: the profile the user had stays.
        m.switchProfile(home.id)
        m.networkChanged(NetworkContext(ssid: "Cafe"))
        #expect(m.activeProfileID == home.id)
        // The same report again changes nothing, even after a manual switch.
        m.switchProfile(fallback)
        m.networkChanged(NetworkContext(ssid: "Cafe"))
        #expect(m.activeProfileID == fallback)
        m.networkChanged(NetworkContext(ssid: "Home-5G"))
        #expect(m.activeProfileID == home.id)
        m.networkChanged(NetworkContext(ssid: "Elsewhere"))
        #expect(m.activeProfileID == fallback)
    }

    @Test func wifiNameAccessFollowsLocationAuthorisation() {
        #expect(WiFiNameAccess.from(.notDetermined) == .notDetermined)
        #expect(WiFiNameAccess.from(.authorizedAlways) == .authorised)
        #expect(WiFiNameAccess.from(.denied) == .denied && WiFiNameAccess.from(.restricted) == .denied)
        let m = AppModel.preview
        #expect(m.wifiNameAccess == .notDetermined)
        m.requestWiFiNameAccess()
        #expect(m.wifiNameAccess == .notDetermined)
    }

    @Test func observedOnlyFlowsAreNotRelabelled() async throws {
        let m = try evaluatingModel()
        var observed = T.flow(T.slack, host: "wss.chat.example", ip: "203.0.113.1")
        observed.verdict = Verdict(action: .allow, source: .filterDisabled, reason: "Monitoring only: this connection was not filtered")
        m.handle(.opened(observed))
        m.refreshConnections()
        m.setAppWideDecision(.deny, for: T.slack)
        m.reevaluateVerdictNow(ofFlow: observed.id)
        await m.settleVerdicts()
        #expect(m.connections[0].verdict == observed.verdict)
    }

    // MARK: - Applications

    @Test func applicationSummariesCountGroupRulesAndVerdicts() {
        let m = T.model()
        let group = m.addAppGroup(name: "Chat apps", members: [T.slack.ref()])
        m.addRule(Rule(action: .deny, condition: RuleCondition(app: .group(group.id)), groupID: m.defaultGroup!.id))
        m.addRule(Rule(action: .allow, condition: RuleCondition(app: .app(T.slack.ref())), groupID: m.defaultGroup!.id))
        m.addRule(Rule(action: .allow, condition: RuleCondition(app: .any), groupID: m.defaultGroup!.id))   // every app: counted for none
        let slack = m.applications().first { $0.app.id == T.slack.id }!
        let browser = m.applications().first { $0.app.id == T.browser.id }!
        #expect(slack.ruleCount == 2 && browser.ruleCount == 0)
        #expect(slack.allowedCount == 4 && slack.deniedCount == 0)
        #expect(browser.allowedCount == 1 && browser.deniedCount == 1)
        #expect(m.rules(for: T.slack).count == 2 && m.rules(targeting: group).count == 1)
    }

    @Test func appWideDecisionCreatesThenUpdatesOneRule() {
        let m = AppModel.preview
        let r1 = m.setAppWideDecision(.allow, for: T.slack)!
        #expect(m.rules.count == 1 && r1.condition.direction == .outgoing && m.appWideRule(for: T.slack, action: .allow)?.id == r1.id)
        m.toggleRule(r1.id)
        let r2 = m.setAppWideDecision(.allow, for: T.slack)!
        #expect(m.rules.count == 1 && r2.id == r1.id && m.rule(id: r1.id)?.isEnabled == true)
        let deny = m.setAppWideDecision(.deny, for: T.slack)!
        #expect(m.rules.count == 2 && deny.condition.direction == .both)
    }

    @Test func newRuleEditorForAnApp() {
        let m = AppModel.preview
        m.presentNewRuleEditor(forApp: T.slack)
        #expect(m.ruleEditorRequest?.isNew == true && m.ruleEditorRequest?.rule.condition.app == .app(T.slack.ref()) && m.ruleEditorRequest?.alert == nil)
    }

    @Test func deletingAnAppGroupNeedsToSayWhatHappensToItsRules() {
        let m = AppModel.preview
        let group = m.addAppGroup(name: "Chat apps", members: [T.slack.ref()])
        let rule = m.addRule(Rule(action: .deny, condition: RuleCondition(app: .group(group.id)), groupID: m.defaultGroup!.id))!
        #expect(!m.deleteAppGroup(group.id, deletingRules: false))
        #expect(m.appGroups.count == 1 && m.rules.count == 1)
        #expect(m.deleteAppGroup(group.id, deletingRules: true))
        #expect(m.appGroups.isEmpty && m.rule(id: rule.id) == nil)
        let empty = m.addAppGroup(name: "Empty")
        #expect(m.deleteAppGroup(empty.id, deletingRules: false))
    }

    // MARK: - Alerts

    @Test func savingTheEditorAnswersTheAlertAndItsFoldedDuplicates() async throws {
        let backend = RecordingBackend()
        let queue = AlertQueue()
        let m = try evaluatingModel(backend: backend, alertQueue: queue)
        let alert = PendingAlert(app: T.slack, endpoint: Endpoint(host: "wss.chat.example", ip: "203.0.113.1", port: 443, transport: .tcp))
        let again = PendingAlert(app: T.slack, endpoint: Endpoint(host: "wss.chat.example", ip: "203.0.113.1", port: 443, transport: .tcp))
        m.enqueueAlert(alert); m.enqueueAlert(again)
        #expect(m.pendingAlerts.count == 1 && m.pendingAlerts[0].attemptCount == 2)

        m.presentNewRuleEditor(for: alert, decision: AlertDecision(action: .allow))
        var request = m.ruleEditorRequest!
        #expect(request.alert?.id == alert.id)
        m.dismissRuleEditor()
        #expect(m.pendingAlerts.count == 1 && m.rules.isEmpty && backend.resolved.isEmpty)

        m.presentNewRuleEditor(for: alert)
        request = m.ruleEditorRequest!
        request.rule.action = .deny
        #expect(m.commitRuleEditor(request))
        #expect(m.pendingAlerts.isEmpty && m.rules.count == 1 && m.rules[0].action == .deny)
        for _ in 0..<200 where backend.resolved.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(backend.resolved.count == 2 && backend.resolved.allSatisfy { $0.decision.action == .deny })
    }

    @Test func answeringAllAlertsCreatesOneRulePerDistinctTargetAndReleasesEveryConnection() async throws {
        let backend = RecordingBackend()
        let queue = AlertQueue()
        let m = try evaluatingModel(backend: backend, alertQueue: queue)
        let a = PendingAlert(app: T.slack, endpoint: Endpoint(host: "a.chat.example", ip: "203.0.113.1", port: 443, transport: .tcp))
        let b = PendingAlert(app: T.slack, endpoint: Endpoint(host: "b.chat.example", ip: "203.0.113.2", port: 443, transport: .tcp))
        let aAgain = PendingAlert(app: T.slack, endpoint: Endpoint(host: "a.chat.example", ip: "203.0.113.1", port: 443, transport: .tcp))
        let c = PendingAlert(app: T.browser, endpoint: Endpoint(host: "other.example", ip: "203.0.113.9", port: 443, transport: .tcp))
        for x in [a, b, aAgain, c] { m.enqueueAlert(x) }
        #expect(m.pendingAlerts.count == 3)

        await m.resolveAllAlerts(decision: AlertDecision(action: .allow, serverScope: .domain))
        #expect(m.pendingAlerts.isEmpty)
        // a and b share chat.example for Slack: one rule. The browser gets its own.
        #expect(m.rules.count == 2 && m.rules.allSatisfy { $0.action == .allow })
        #expect(Set(m.rules.map(\.sortOrder)).count == 2)
        #expect(Set(backend.resolved.map(\.alert.id)) == Set([a, b, aAgain, c].map(\.id)))

        for x in [PendingAlert(app: T.slack, endpoint: a.endpoint), PendingAlert(app: T.browser, endpoint: c.endpoint)] { m.enqueueAlert(x) }
        await m.resolveAllAlerts(decision: AlertDecision(action: .allow, serverScope: .domain))
        #expect(m.rules.count == 2 && m.pendingAlerts.isEmpty)
    }

    @Test func answeringAllAlertsForAWhileSharesOneTimedRule() async throws {
        let m = try evaluatingModel(backend: RecordingBackend(), alertQueue: AlertQueue())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        m.clock = { now }
        m.enqueueAlert(PendingAlert(app: T.slack, endpoint: Endpoint(host: "a.chat.example", ip: "203.0.113.1", port: 443, transport: .tcp)))
        m.enqueueAlert(PendingAlert(app: T.slack, endpoint: Endpoint(host: "b.chat.example", ip: "203.0.113.2", port: 443, transport: .tcp)))
        await m.resolveAllAlerts(decision: AlertDecision(action: .allow, serverScope: .domain, remember: .fifteenMinutes))
        #expect(m.rules.map(\.lifetime) == [.until(now.addingTimeInterval(900))])
    }

    @Test func ruleEditorOffersTheSameLifetimes() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var draft = RuleDraft(rule: Rule(action: .allow, condition: RuleCondition(server: .host("a.example")), groupID: UUID()), now: now)
        func built() -> RuleLifetime? { if case .success(let r) = draft.build(now: now) { r.lifetime } else { nil } }
        for d in RuleLifetime.presetDurations {
            draft.lifetime = .duration(d)
            #expect(built() == .until(now.addingTimeInterval(d)))
            #expect(draft.lifetimePhrase == TimeText.durationPhrase(d))
        }
        draft.lifetime = .untilLogout
        #expect(built() == .untilLogout && draft.lifetimePhrase == nil)
        draft.lifetime = .untilRestart
        #expect(built() == .untilRestart)
        // Until Quit needs one app.
        draft.lifetime = .untilQuit
        #expect(built() == nil)
        #expect(RuleDraft(rule: Rule(action: .allow, condition: RuleCondition(), lifetime: .untilLogout, groupID: UUID())).lifetime == .untilLogout)
    }

    @Test func draftKeepsCountries() {
        let rule = Rule(action: .deny, condition: RuleCondition(server: .country(["DE", "FR"])), groupID: UUID())
        var draft = RuleDraft(rule: rule)
        guard case .success(let same) = draft.build() else { Issue.record("draft did not build"); return }
        #expect(same.condition == rule.condition)
        draft.countries = []
        guard case .failure(let errors) = draft.build() else { Issue.record("no country was accepted"); return }
        #expect(errors.messages == ["Choose at least one country."])
    }

    @Test func ruleEditorBuildsASchedule() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var draft = RuleDraft(rule: Rule(action: .deny, condition: RuleCondition(server: .host("a.example")), groupID: UUID()), now: now)
        #expect(!draft.isScheduled && draft.weekdays == RuleSchedule.workdays)
        guard case .success(let always) = draft.build(now: now) else { Issue.record("draft did not build"); return }
        #expect(always.schedule == nil)
        draft.isScheduled = true
        draft.startTime = RuleDraft.time(minutes: 22 * 60)
        draft.endTime = RuleDraft.time(minutes: 6 * 60 + 30)
        guard case .success(let rule) = draft.build(now: now) else { Issue.record("draft did not build"); return }
        #expect(rule.schedule == RuleSchedule(weekdays: RuleSchedule.workdays, start: 22 * 60, end: 6 * 60 + 30))
        #expect(RuleDraft(rule: rule, now: now).isScheduled)
        #expect(RuleSentence.make(rule, appGroups: []).contains("on weekdays from "))
        #expect(RuleText.schedule(rule.schedule!).hasPrefix("Weekdays, ") && RuleText.schedule(rule.schedule!).hasSuffix(" the next day"))
        draft.weekdays = []
        #expect(draft.build(now: now) == .failure(DraftErrors(messages: ["Choose at least one day."])))
    }

    @Test func lifetimeColumnSortsSoonestToEndFirst() throws {
        let m = try evaluatingModel()
        let g = try #require(m.groups.first)
        let now = Date()
        let lifetimes: [RuleLifetime] = [.forever, .untilRestart, .until(now.addingTimeInterval(86_400)), .untilLogout,
                                         .until(now.addingTimeInterval(300)), .untilQuit]
        for (i, l) in lifetimes.enumerated() {
            let app: AppMatcher = l == .untilQuit ? .app(T.slack.ref()) : .any
            m.addRule(Rule(action: .allow, condition: RuleCondition(app: app, server: .host("h\(i).example")), lifetime: l, groupID: g.id))
        }
        let sorted = m.ruleRows(suggestions: [:]).sorted { $0.lifetimeSort < $1.lifetimeSort }.map(\.rule.lifetime)
        #expect(sorted == [.until(now.addingTimeInterval(300)), .until(now.addingTimeInterval(86_400)), .untilQuit, .untilLogout, .untilRestart, .forever])
    }

    @Test func timeLeftCountsWholeMinutes() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(RuleText.timeLeft(until: now, now: now) == "Expired")
        #expect(RuleText.timeLeft(until: now.addingTimeInterval(30), now: now) == RuleText.timeLeft(until: now.addingTimeInterval(60), now: now))
        #expect(RuleText.timeLeft(until: now.addingTimeInterval(3900), now: now).hasSuffix(" left"))
    }

    @Test func withAlertsOffHeldConnectionsAreLetThroughInsteadOfWaiting() async throws {
        let backend = RecordingBackend()
        let queue = AlertQueue()
        let m = try evaluatingModel(backend: backend, alertQueue: queue)
        let a = PendingAlert(app: T.slack, endpoint: Endpoint(host: "a.chat.example", ip: "203.0.113.1", port: 443, transport: .tcp))
        let b = PendingAlert(app: T.browser, endpoint: Endpoint(host: "b.site.example", ip: "203.0.113.2", port: 443, transport: .tcp))
        m.enqueueAlert(a)
        #expect(m.pendingAlerts.count == 1)

        m.updateSettings { $0.showAlerts = false }
        m.enqueueAlert(b)
        #expect(m.pendingAlerts.isEmpty && m.rules.isEmpty)
        for _ in 0..<200 where backend.resolved.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(Set(backend.resolved.map(\.alert.id)) == [a.id, b.id])
        #expect(backend.resolved.allSatisfy { $0.decision.action == .allow && $0.decision.remember == .once && $0.decision.origin == .alertsOff })
    }

    @Test func denyingWithoutTheAppNeedsAlertsToBeOn() throws {
        let m = try evaluatingModel(alertQueue: AlertQueue())
        #expect(!m.engineConfiguration.denyWhenNoAppToAsk)
        m.updateSettings { $0.denyWhenNoAppToAsk = true }
        #expect(m.engineConfiguration.denyWhenNoAppToAsk)
        m.updateSettings { $0.showAlerts = false }
        #expect(!m.engineConfiguration.denyWhenNoAppToAsk && m.settings.denyWhenNoAppToAsk)
    }

    @Test func aFullAlertQueueDeniesOnceAndSaysSoOnce() async throws {
        let backend = RecordingBackend()
        let queue = AlertQueue(capacity: 2)
        let m = try evaluatingModel(backend: backend, alertQueue: queue)
        queue.onOverflow = { [weak m] in m?.alertQueueOverflowed($0) }
        func alert(_ n: Int) -> PendingAlert {
            PendingAlert(app: T.slack, endpoint: Endpoint(host: "h\(n).example", ip: "203.0.113.\(n)", port: 443, transport: .tcp))
        }
        let waiting = [alert(1), alert(2)], extra = [alert(3), alert(4)]
        for a in waiting + extra { m.enqueueAlert(a) }
        #expect(m.pendingAlerts.count == 2 && m.lastError?.title == "Too many alerts are waiting")
        let first = m.lastError?.id
        m.lastError = nil
        m.enqueueAlert(alert(5))
        #expect(m.lastError == nil)   // told once while the queue stays full
        for _ in 0..<200 where backend.resolved.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(backend.resolved.count == 3 && backend.resolved.allSatisfy { $0.decision.action == .deny && $0.decision.origin == .queueFull })
        await m.resolveAlert(waiting[0], decision: AlertDecision(action: .allow, remember: .once))
        m.enqueueAlert(alert(6)); m.enqueueAlert(alert(7))
        #expect(m.lastError != nil && m.lastError?.id != first)
    }

    @Test func anAskRuleFromTheEditorDoesNotAnswerTheAlert() throws {
        let queue = AlertQueue()
        let m = try evaluatingModel(alertQueue: queue)
        let alert = PendingAlert(app: T.slack, endpoint: Endpoint(host: "wss.chat.example", ip: "203.0.113.1", port: 443, transport: .tcp))
        m.enqueueAlert(alert)
        m.presentNewRuleEditor(for: alert)
        var request = m.ruleEditorRequest!
        request.rule.action = .ask
        #expect(m.commitRuleEditor(request))
        #expect(m.pendingAlerts.count == 1)
    }

    @Test func newAlertsPlayTheSoundOnlyWhenAskedOncePerQueuedAlertAndOncePerBurst() throws {
        let m = try evaluatingModel(alertQueue: AlertQueue())
        let plays = Counter()
        m.alertSound = { plays.bump() }
        let ep = Endpoint(host: "wss.chat.example", ip: "203.0.113.1", port: 443, transport: .tcp)
        m.enqueueAlert(PendingAlert(app: T.slack, endpoint: ep))
        #expect(plays.value == 0)
        m.updateSettings { $0.playAlertSound = true }
        m.enqueueAlert(PendingAlert(app: T.slack, endpoint: ep))
        #expect(plays.value == 0)
        m.enqueueAlert(PendingAlert(app: T.browser, endpoint: ep))
        #expect(plays.value == 1)
        m.enqueueAlert(PendingAlert(app: T.slack, endpoint: Endpoint(host: "burst.example", ip: "203.0.113.7", port: 443, transport: .tcp)))
        #expect(plays.value == 1)
        m.lastAlertSoundAt = .distantPast
        m.enqueueAlert(PendingAlert(app: T.slack, endpoint: Endpoint(host: "later.example", ip: "203.0.113.8", port: 443, transport: .tcp)))
        #expect(plays.value == 2)
        m.updateSettings { $0.showAlerts = false }
        m.enqueueAlert(PendingAlert(app: T.browser, endpoint: Endpoint(host: "other.example", ip: "203.0.113.9", port: 443, transport: .tcp)))
        #expect(plays.value == 2)
    }

    // MARK: - Blocklists

    @Test func importingTheSameFileAgainRefreshesTheList() async throws {
        let m = AppModel.preview
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("egron-\(UUID().uuidString).txt")
        try "ads.example\ntracker.example\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try await m.importBlocklist(url: url)
        m.toggleBlocklist(first.id)   // the user turned it off; refreshing must not turn it back on
        try "tracker.example\nads.example\ninvalid line\n".write(to: url, atomically: true, encoding: .utf8)
        let unchanged = try await m.importBlocklist(url: url)
        #expect(unchanged.version == first.version && unchanged.skippedLines == 1 && !unchanged.isEnabled)
        try "ads.example\nnew.example\nmore.example\n".write(to: url, atomically: true, encoding: .utf8)
        let second = try await m.importBlocklist(url: url)
        #expect(second.id == first.id && m.blocklists.count == 1)
        #expect(m.blocklists[0].entries.map(\.value) == ["ads.example", "new.example", "more.example"] && !m.blocklists[0].isEnabled)
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("egron-\(UUID().uuidString).txt")
        try "a.example\n".write(to: other, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: other) }
        async let x = m.importBlocklist(url: other)
        async let y = m.importBlocklist(url: other)
        _ = try await (x, y)
        #expect(m.blocklists.count == 2)
        // A list stored with an un-normalised path is still recognised.
        m.blocklists[1].source = .imported(path: other.deletingLastPathComponent().path + "/./" + other.lastPathComponent)
        _ = try await m.importBlocklist(url: other)
        #expect(m.blocklists.count == 2)
        await m.flushPersistence()
        #expect(try await m.store.loadSnapshot().blocklists.count == 2)
    }

    @Test func exportingABlocklistWritesOneEntryPerLine() async throws {
        let m = AppModel.preview
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("egron-\(UUID().uuidString).txt")
        try "ads.example\n198.51.100.0/24\n".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let list = try await m.importBlocklist(url: url)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("egron-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: out) }
        try m.exportBlocklist(list.id, to: out)
        #expect(try String(contentsOf: out, encoding: .utf8) == "ads.example\n198.51.100.0/24\n")
        #expect(throws: (any Error).self) { try m.exportBlocklist(UUID(), to: out) }
    }

    @Test func blockedTodayStartsAgainAtLocalMidnight() {
        let m = AppModel.preview
        m.blocklists = [Blocklist(name: "x", source: .imported(path: "/x"), entries: [BlocklistEntry("ads.example")!])]
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        m.resetDailyCounters(now: noon)
        m.blocklists[0].blockedToday = 7
        m.resetDailyCounters(now: noon.addingTimeInterval(3 * 3600))
        #expect(m.blocklists[0].blockedToday == 7)
        m.resetDailyCounters(now: noon.addingTimeInterval(13 * 3600))
        #expect(m.blocklists[0].blockedToday == 0 && m.dirtyBlocklistIDs.contains(m.blocklists[0].id))
        m.blocklists[0].blockedToday = 3
        m.clock = { noon.addingTimeInterval(14 * 3600) }
        m.secondTick(1)
        #expect(m.blocklists[0].blockedToday == 3)
        m.clock = { noon.addingTimeInterval(40 * 3600) }
        m.secondTick(2)
        #expect(m.blocklists[0].blockedToday == 0)
    }

    @Test func theDayMarkerIsPersistedAndCheckedAtLoad() async throws {
        let store = try Store(location: .memory)
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        let list = Blocklist(name: "x", source: .imported(path: "/x"), entries: [BlocklistEntry("ads.example")!], blockedToday: 5)
        try await store.save(blocklist: list)
        try await store.setSetting(StoreKey.blockedTodayStart, String(Int(Calendar.current.startOfDay(for: noon).timeIntervalSince1970)))

        let sameDay = AppModel(store: store)
        sameDay.watchesNetwork = false; sameDay.loginItem = NoLoginItem()
        sameDay.clock = { noon.addingTimeInterval(3600) }
        await sameDay.start()
        #expect(sameDay.blocklists.first?.blockedToday == 5)
        await sameDay.stop()

        let nextDay = AppModel(store: store)
        nextDay.watchesNetwork = false; nextDay.loginItem = NoLoginItem()
        nextDay.clock = { noon.addingTimeInterval(30 * 3600) }
        await nextDay.start()
        #expect(nextDay.blocklists.first?.blockedToday == 0)
        await nextDay.flushPersistence()
        #expect(try await store.loadSnapshot().blocklists.first?.blockedToday == 0)
        await nextDay.stop()
    }

    // MARK: - Settings

    @Test func launchAtLoginIsOwnedByTheModel() {
        let m = AppModel.preview
        let login = FakeLoginItem()
        m.loginItem = login
        m.updateSettings { $0.launchAtLogin = true }
        #expect(m.settings.launchAtLogin && login.status == .enabled && m.loginItemStatus == .enabled)
        login.status = .disabled
        m.syncLoginItem()
        #expect(!m.settings.launchAtLogin)
        login.failure = CocoaError(.fileWriteNoPermission)
        m.updateSettings { $0.launchAtLogin = true }
        #expect(!m.settings.launchAtLogin && m.lastError != nil)
        login.failure = nil
        login.status = .requiresApproval
        m.syncLoginItem()
        #expect(m.settings.launchAtLogin && m.loginItemStatus == .requiresApproval)
    }

    @Test func turningLocationsOffHidesThemFromSearchAndTrafficReports() {
        let m = T.model()
        m.monitorRange = .h24
        m.searchText = "frankfurt"
        #expect(m.filteredConnections.count == 1)
        #expect(!m.trafficReport(range: .h24).countries.isEmpty)
        m.monitorGrouping = .countries
        m.updateSettings { $0.showLocations = false }
        #expect(m.filteredConnections.isEmpty)
        let report = m.trafficReport(range: .h24)
        #expect(report.countries.isEmpty && report.topDestinations.allSatisfy { $0.countryCode == "??" })
        #expect(m.monitorGrouping == .apps)
        m.updateSettings { $0.showLocations = true }
        #expect(!m.trafficReport(range: .h24).countries.isEmpty)
    }

    // MARK: - Caches

    @Test func suggestionsAreAnalysedOncePerRulesRevision() {
        let m = AppModel.preview
        let calls = Counter()
        m.appInstalled = { _ in calls.bump(); return false }
        let rule = m.addRule(Rule(action: .allow, condition: RuleCondition(app: .app(T.slack.ref())), groupID: m.defaultGroup!.id))!
        #expect(m.suggestion(for: rule) == .appMissing)
        _ = m.ruleSuggestions; _ = m.suggestion(for: rule)
        let afterFirst = calls.value
        _ = m.explanation(for: rule); _ = m.explanation(for: rule)
        #expect(calls.value == afterFirst + 1)
        _ = m.ruleSuggestions
        #expect(calls.value == afterFirst + 1)
        m.addRule(Rule(action: .deny, condition: RuleCondition(app: .app(T.browser.ref())), groupID: m.defaultGroup!.id))
        #expect(m.ruleSuggestions.count == 2 && calls.value > afterFirst + 1)
    }

    @Test func redundantSuggestionsFollowProfilesAndSubscribedRules() throws {
        let m = AppModel.preview
        let mine = m.defaultGroup!.id
        let extra = RuleGroup(name: "Extra")
        var subscribed = RuleGroup(name: "Subscribed")
        subscribed.subscription = RuleSubscription(url: try #require(URL(string: "https://example.com/rules")), at: Date())
        m.groups += [extra, subscribed]
        m.profiles[0].enabledGroupIDs = [mine, extra.id]
        func rule(_ action: RuleAction, _ server: ServerMatcher, _ group: UUID) -> Rule {
            Rule(action: action, condition: RuleCondition(server: server), groupID: group)
        }
        let narrow = rule(.deny, .host("ads.cdn.example.com"), mine)
        m.rules = [narrow, rule(.deny, .domain("example.com"), extra.id)]
        #expect(m.suggestion(for: narrow) == .redundant)
        m.profiles[0].enabledGroupIDs = [mine]
        #expect(m.suggestion(for: narrow) == nil)
        m.profiles[0].enabledGroupIDs = [mine, extra.id, subscribed.id]
        #expect(m.suggestion(for: narrow) == .redundant)
        m.rules.append(rule(.allow, .domain("cdn.example.com"), subscribed.id))
        #expect(m.suggestion(for: narrow) == nil)
    }

    @Test func suggestionsAndExplanationsFollowBlocklistChanges() throws {
        let m = AppModel.preview
        let group = m.defaultGroup!.id
        let narrow = Rule(action: .allow, condition: RuleCondition(server: .host("ads.example")), groupID: group)
        m.rules = [Rule(action: .allow, condition: RuleCondition(), groupID: group), narrow]
        #expect(m.suggestion(for: narrow) == .redundant)
        let original = m.explanation(for: narrow)
        m.blocklists = [Blocklist(name: "Ads", source: .imported(path: "ads"), entries: [try #require(BlocklistEntry("ads.example"))])]
        m.profiles[0].enabledBlocklistIDs.insert(m.blocklists[0].id)
        #expect(m.suggestion(for: narrow) == nil)
        #expect(m.explanation(for: narrow) != original)
        m.blocklists[0].isEnabled = false
        #expect(m.suggestion(for: narrow) == .redundant)
        #expect(m.explanation(for: narrow) == original)
    }

    @Test func aMovedAppIsNotReportedMissing() {
        let m = AppModel.preview
        let old = "/Applications/Moved/Finder.app/Contents/MacOS/Finder"
        #expect(m.appInstalled(AppRef(name: "Finder", bundleID: "com.apple.finder", path: old)))
        #expect(!m.appInstalled(AppRef(name: "Finder", bundleID: "com.apple.finder", path: old, identifyBy: .path)))
        #expect(!m.appInstalled(AppRef(name: "Gone", bundleID: "example.egron.not-installed", path: old)))
    }

    @Test func trafficReportsAreCachedUntilTheDataChanges() {
        let m = T.model()
        let first = m.trafficReport(range: .h24)
        #expect(m.trafficReport(range: .h24) == first)
        m.handle(TrafficSampleEvent(app: T.slack, at: Date(), bytesIn: 500, bytesOut: 0))
        #expect(m.trafficReport(range: .h24).totals.bytesIn == first.totals.bytesIn + 500)
        let revision = m.trafficRevision
        m.secondTick(1)
        #expect(m.trafficRevision == revision + 1)
        #expect(m.trafficApplications(range: .h24).map(\.name).sorted() == ["Browser", "Slack"])
        m.clearHistory()
        #expect(m.trafficReport(range: .h24).totals.connections == 0 && m.trafficApplications(range: .h24).isEmpty)
    }

    @Test func monitorStateLivesInTheModel() {
        let m = AppModel.preview
        m.monitorGrouping = .domains
        m.monitorExpanded = ["domains:chat.example"]
        m.monitorFilter.liveOnly = true
        #expect(m.monitorFilter.isActive)
        let live = T.flow(T.slack, host: "a.chat.example", ip: "203.0.113.1")
        var closed = T.flow(T.slack, host: "b.chat.example", ip: "203.0.113.2"); closed.isLive = false
        #expect(m.monitorFilter.accepts(live) && !m.monitorFilter.accepts(closed))
    }
}
