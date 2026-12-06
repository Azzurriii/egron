import Foundation
import Testing
import EgronCore
@testable import EgronUI

/// Separators in All Rules: named, colored, collapsible sections that only arrange the list.
@MainActor
@Suite("Rule separators") struct RuleSeparatorTests {
    private static func model() -> (AppModel, Rule, Rule) {
        let m = AppModel.preview
        let a = m.addRule(Rule(action: .allow, condition: RuleCondition(app: .app(T.slack.ref())), groupID: m.groups[0].id))!
        let b = m.addRule(Rule(action: .deny, condition: RuleCondition(app: .app(T.browser.ref())), groupID: m.groups[0].id))!
        return (m, a, b)
    }

    private static func rows(_ m: AppModel, byApp: Bool = true, collapsedApps: Set<String> = [], searching: Bool = false) -> [RuleRow] {
        RuleRow.sectioned(m.ruleRows(suggestions: [:]), separators: m.ruleSeparators, byApplication: byApp,
                          collapsedApps: collapsedApps, searching: searching, filtered: false)
    }

    @Test func aSeparatorHoldsAGroupAndSwitchesItOff() throws {
        let m = AppModel(store: try Store(location: .memory), evaluator: CachedRuleEvaluator())
        m.bootstrapDefaults()
        let group = m.addGroup(name: "Apple Services")
        let deny = Rule(action: .deny, condition: RuleCondition(app: .app(T.slack.ref())), groupID: group.id)
        let first = try #require(m.addRule(deny))
        let section = m.addSeparator(name: "Apple", color: .gray)
        m.assignGroups([group.id], toSeparator: section.id)
        #expect(m.ruleSeparators.holder(of: first.id, group: group.id)?.id == section.id)
        let request = ConnectionRequest(app: T.slack, host: nil, ip: "203.0.113.1", port: 443)
        #expect(m.evaluator?.evaluate(request, configuration: m.engineConfiguration, now: Date()).matchedRuleID == first.id)

        m.setSeparator(section.id, active: false)
        #expect(m.evaluator?.evaluate(request, configuration: m.engineConfiguration, now: Date()).matchedRuleID == nil)
        // The rule's own switch is left as it was.
        #expect(m.rule(id: first.id)?.isEnabled == true)
        #expect(m.ruleRows(suggestions: [:]).first { $0.id == first.id }?.isInert == true)

        m.assign([first.id], toSeparator: nil)
        #expect(m.ruleSeparators.holder(of: first.id, group: group.id) == nil)
        #expect(m.evaluator?.evaluate(request, configuration: m.engineConfiguration, now: Date()).matchedRuleID == first.id)
    }

    @Test func aSeparatorMovesBelowTheOtherRulesAndBack() throws {
        let m = AppModel(store: try Store(location: .memory), evaluator: CachedRuleEvaluator())
        let a = m.addSeparator(name: "BLOCKLISTS", color: .red)
        let b = m.addSeparator(name: "Block ALL", color: .gray)
        m.moveSeparatorToEnd(b.id, bottom: true)
        #expect(m.separatorSlots == [a.id, nil, b.id])
        m.moveSeparator(a.id, by: 1)
        #expect(m.separatorSlots == [nil, a.id, b.id])
        let c = m.addSeparator(name: "New", color: .blue)
        #expect(m.separatorSlots == [c.id, nil, a.id, b.id])
        m.moveSeparator(b.id, before: c.id)
        #expect(m.separatorSlots == [b.id, c.id, nil, a.id])
        m.assign([a.id], toSeparator: c.id)
        #expect(m.ruleSeparators.map(\.members) == [[], [], []])
        m.setSeparatorsCollapsed(true)
        #expect(m.ruleSeparators.allSatisfy { $0.isCollapsed })
    }

    @Test func aBlocklistRowIsNamedAfterItsList() {
        let m = AppModel.preview
        m.blocklists = [Blocklist(name: "CERT Polska Domains", source: .builtIn(version: 1), updatedAt: .distantPast)]
        let rows = m.blocklistRuleRows()
        #expect(rows.map(\.appName) == ["CERT Polska Domains"])
        #expect(rows[0].matches(search: "cert polska"))
    }

    @Test func aNamedRuleForAnyAppIsListedUnderItsName() {
        let m = AppModel.preview
        let group = RuleGroup(name: "My Rules")
        m.groups = [group]
        m.rules = [Rule(name: "Block Telemetry", action: .deny, condition: RuleCondition(), groupID: group.id),
                   Rule(action: .deny, condition: RuleCondition(port: .single(25)), groupID: group.id)]
        let rows = RuleRow.grouped(byApplication: m.ruleRows(suggestions: [:]))
        #expect(Set(rows.map(\.appName)) == ["Block Telemetry", "Any app"])
        #expect(rows.allSatisfy { $0.group?.isSingle == true })
    }

    @Test func membersFollowTheirSeparatorAndNothingAboutTheRuleChanges() {
        let (m, a, b) = Self.model()
        let s = m.addSeparator(name: "Blocklists", color: .red)
        m.assign([b.id], toSeparator: s.id)
        let rows = Self.rows(m)
        #expect(rows.map(\.id) == [s.id, b.id, a.id])
        #expect(rows[0].separator?.count == 1 && rows[1].separatorID == s.id && rows[2].separatorID == nil)
        #expect(m.rule(id: b.id) == b)
    }

    @Test func aRuleIsInOneSeparatorAtATimeAndCanLeave() {
        let (m, a, _) = Self.model()
        let first = m.addSeparator(name: "One", color: .blue), second = m.addSeparator(name: "Two", color: .green)
        m.assign([a.id], toSeparator: first.id)
        m.assign([a.id], toSeparator: second.id)
        #expect(m.ruleSeparators.map(\.members) == [[], [a.id]])
        m.assign([a.id], toSeparator: nil)
        #expect(m.ruleSeparators.map(\.members) == [[], []])
    }

    @Test func aCollapsedSeparatorHidesItsRulesUntilASearch() {
        let (m, a, b) = Self.model()
        var s = m.addSeparator(name: "Hidden", color: .gray)
        m.assign([a.id, b.id], toSeparator: s.id)
        s = m.ruleSeparators[0]
        s.isCollapsed = true
        m.updateSeparator(s)
        #expect(Self.rows(m).map(\.id) == [s.id])
        #expect(Self.rows(m)[0].separator?.count == 2)
        #expect(Self.rows(m, searching: true).count == 3)
    }

    @Test func oneApplicationInTwoSectionsKeepsRowIdentitiesUnique() {
        let (m, a, _) = Self.model()
        let other = m.addRule(Rule(action: .deny, condition: RuleCondition(app: .app(T.slack.ref()), port: .single(80)), groupID: m.groups[0].id))!
        let third = m.addRule(Rule(action: .deny, condition: RuleCondition(app: .app(T.slack.ref()), port: .single(81)), groupID: m.groups[0].id))!
        let fourth = m.addRule(Rule(action: .deny, condition: RuleCondition(app: .app(T.slack.ref()), port: .single(82)), groupID: m.groups[0].id))!
        let s = m.addSeparator(name: "One", color: .blue)
        m.assign([a.id, third.id], toSeparator: s.id)
        let keys = Set(Self.rows(m).compactMap(\.group?.key))
        let collapsed = Self.rows(m, collapsedApps: keys)
        #expect(Set(collapsed.map(\.id)).count == collapsed.count)
        #expect(collapsed.first { $0.separatorID == s.id && $0.isCollapsed }?.group?.hiddenIDs == [a.id, third.id])
        #expect(collapsed.contains { $0.group?.hiddenIDs == [other.id, fourth.id] })
    }

    @Test func deletingASeparatorKeepsItsRulesAndOrderCanChange() {
        let (m, a, _) = Self.model()
        let one = m.addSeparator(name: "One", color: .blue), two = m.addSeparator(name: "Two", color: .green)
        m.assign([a.id], toSeparator: one.id)
        m.moveSeparator(two.id, by: -1)
        #expect(m.ruleSeparators.map(\.name) == ["Two", "One"])
        m.deleteSeparator(one.id)
        #expect(m.ruleSeparators.map(\.name) == ["Two"] && m.rule(id: a.id) != nil)
    }

    @Test func separatorsSurviveARestart() async throws {
        let store = try Store(location: .memory)
        let m = AppModel(store: store)
        await m.start()
        let s = m.addSeparator(name: "Kept", color: .teal)
        let id = UUID()
        m.assign([id], toSeparator: s.id)
        await m.flushPersistence()
        let again = AppModel(store: store)
        await again.start()
        #expect(again.ruleSeparators == [RuleSeparator(id: s.id, name: "Kept", color: .teal, members: [id])])
    }
}
