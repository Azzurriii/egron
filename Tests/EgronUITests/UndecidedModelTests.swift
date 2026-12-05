import Foundation
import Testing
import EgronCore
@testable import EgronUI

/// Connections no rule or blocklist decides, and the one-click rules that settle them.
@MainActor
@Suite("Undecided connections") struct UndecidedModelTests {
    private static func model() throws -> AppModel {
        let m = AppModel(store: try Store(location: .memory), evaluator: CachedRuleEvaluator())
        m.bootstrapDefaults()
        m.isLoaded = true
        return m
    }

    /// As the observer records it: allowed, and only said to be unfiltered.
    private static func observed(_ host: String, ip: String = "203.0.113.1", app: AppIdentity = T.slack) -> Connection {
        var c = T.flow(app, host: host, ip: ip)
        c.verdict = Verdict(action: .allow, source: .filterDisabled, reason: "Monitoring only")
        return c
    }

    private static func undecided(_ m: AppModel) -> Set<String> { m.undecidedIDs(among: m.connections) }

    private static func listed(_ m: AppModel, _ list: [Connection]) {
        for c in list { m.handle(.opened(c)) }
        m.refreshConnections()
    }

    @Test func aConnectionNoRuleDecidesIsUndecidedWhateverWasRecorded() throws {
        let m = try Self.model()
        let c = Self.observed("a.chat.example")
        Self.listed(m, [c])
        #expect(Self.undecided(m) == [c.id])
    }

    @Test func oneDecisionSettlesEveryConnectionItCovers() throws {
        let m = try Self.model()
        let a = Self.observed("a.chat.example"), b = Self.observed("b.chat.example", ip: "203.0.113.2")
        let other = Self.observed("www.site.example", ip: "203.0.113.3", app: T.browser)
        Self.listed(m, [a, b, other])
        #expect(Self.undecided(m).count == 3)

        let rule = try #require(m.decideUndecided(.allow, for: a))
        #expect(rule.condition.server == .domain("chat.example") && rule.condition.port == .single(443))
        #expect(rule.lifetime == .forever && !rule.isUnapproved)
        #expect(Self.undecided(m) == [other.id])
    }

    @Test func aSecondClickOnACoveredConnectionMakesNoDuplicate() throws {
        let m = try Self.model()
        let a = Self.observed("a.chat.example"), b = Self.observed("b.chat.example", ip: "203.0.113.2")
        Self.listed(m, [a, b])
        m.decideUndecided(.allow, for: a)
        #expect(m.decideUndecided(.deny, for: b) == nil)
        #expect(m.rules.count == 1)
    }

    @Test func theRuleFollowsTheDefaultAlertScope() throws {
        let m = try Self.model()
        m.settings.defaultAlertScope = .host
        let c = Self.observed("a.chat.example")
        Self.listed(m, [c])
        #expect(m.decideUndecided(.deny, for: c)?.condition.server == .host("a.chat.example"))
        m.presentNewRuleEditor(for: Self.observed("x.site.example", app: T.browser))
        #expect(m.ruleEditorRequest?.rule.condition.server == .host("x.site.example"))
    }

    @Test func deletingTheRuleMakesTheConnectionUndecidedAgain() throws {
        let m = try Self.model()
        let c = Self.observed("a.chat.example")
        Self.listed(m, [c])
        let rule = try #require(m.decideUndecided(.allow, for: c))
        #expect(Self.undecided(m).isEmpty)
        _ = m.deleteRule(rule.id)
        #expect(Self.undecided(m) == [c.id])
    }

    @Test func monitoringModeAndAFilterTurnedOffDoNotHideUndecided() throws {
        let m = try Self.model()
        let c = Self.observed("a.chat.example")
        Self.listed(m, [c])
        m.setMonitorOnly(true)
        m.setFilterEnabled(false)
        #expect(Self.undecided(m) == [c.id])
    }

    @Test func aOneTimeAnswerIsADecision() throws {
        let m = try Self.model()
        var c = Self.observed("a.chat.example")
        c.verdict = Verdict(action: .allow, source: .oneTimeDecision, reason: "Once")
        Self.listed(m, [c])
        #expect(Self.undecided(m).isEmpty)
    }

    @Test func theMonitorMarksFiltersAndCountsUndecidedRows() throws {
        let m = try Self.model()
        let a = Self.observed("a.chat.example")
        let b = Self.observed("www.site.example", ip: "203.0.113.3", app: T.browser)
        Self.listed(m, [a, b])
        m.decideUndecided(.allow, for: a)

        let vm = MonitorViewModel()
        vm.start(model: m)
        defer { vm.stop() }
        #expect(vm.groups.map(\.undecidedCount).sorted() == [0, 1])
        #expect(vm.rowsByID[b.id]?.isUndecided == true && vm.rowsByID[a.id]?.isUndecided == false)
        #expect(m.monitorSummary.contains("1 undecided"))

        m.monitorFilter.decision = .undecided
        vm.refresh()
        #expect(vm.groups.flatMap(\.servers).map(\.id) == [b.id])
    }
}

@MainActor
@Suite("Go to the deciding rule") struct DecidingRuleModelTests {
    @Test func anObservedConnectionFindsTheRuleThatWouldDecideIt() throws {
        let m = AppModel(store: try Store(location: .memory), evaluator: CachedRuleEvaluator())
        m.bootstrapDefaults()
        var c = T.flow(T.slack, host: "a.chat.example", ip: "203.0.113.1")
        c.verdict = Verdict(action: .allow, source: .filterDisabled, reason: "Monitoring only")
        #expect(m.decidingRule(for: c) == nil)
        let rule = try #require(m.addRule(Rule(action: .deny, condition: RuleCondition(app: .app(T.slack.ref())), groupID: m.groups[0].id)))
        #expect(m.decidingRule(for: c)?.id == rule.id)
        m.showRule(rule.id)
        #expect(m.route == .rules && m.selectedRuleID == rule.id)
    }
}
