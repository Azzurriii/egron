import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor struct EvaluationOrderTests {
    private func model() -> (AppModel, allow: Rule, deny: Rule, web: Rule) {
        let m = AppModel.preview
        let group = RuleGroup(name: "My Rules")
        m.groups = [group]
        let allow = Rule(action: .allow, condition: RuleCondition(port: .single(22)), groupID: group.id)
        let deny = Rule(action: .deny, condition: RuleCondition(direction: .both), groupID: group.id)
        let web = Rule(action: .allow, condition: RuleCondition(port: .single(443)), groupID: group.id)
        m.rules = [allow, deny, web]
        return (m, allow, deny, web)
    }

    @Test func switchingOnKeepsPrecedenceAndAMoveCanBeUndone() {
        let (m, allow, deny, web) = model()
        m.setTopToBottom(true)
        #expect(m.evaluationOrder?.last == deny.id)
        #expect(m.engineConfiguration.order == m.evaluationOrder)
        let before = m.evaluationOrder
        m.moveInOrder([deny.id], before: before?.first, separator: nil)
        #expect(m.evaluationOrder?.first == deny.id)
        let unreachable = Set(m.ruleSuggestions.filter { $0.kind == .unreachable }.map(\.ruleID))
        let expected: Set<UUID> = [allow.id, web.id]
        #expect(unreachable == expected)
        m.undoOrderChange()
        #expect(m.evaluationOrder == before)
        m.setTopToBottom(false)
        #expect(m.engineConfiguration.order == nil)
    }

    @Test func movingARuleIntoASeparatorLeavesTheSeparatorInPlace() {
        let (m, allow, deny, web) = model()
        m.setTopToBottom(true)
        let bottom = m.addSeparator(name: "End", color: .red)
        m.assign([deny.id], toSeparator: bottom.id)
        m.assign([web.id], toSeparator: bottom.id)
        #expect(m.evaluationOrder == [allow.id, deny.id, web.id])
        let rows = RuleRow.inOrder(m.ruleRows(suggestions: [:]), order: m.evaluationOrder ?? [], separators: m.ruleSeparators,
                                   searching: false, filtered: false)
        #expect(rows.map(\.id) == [allow.id, bottom.id, deny.id, web.id])
        #expect(rows.compactMap(\.position) == [1, 2, 3])
    }

    @Test func oneClickRulesAreEffective() {
        let (m, _, deny, _) = model()
        m.setTopToBottom(true)
        let block = m.addRule(Rule(action: .deny, condition: RuleCondition(server: .host("bad.example")), groupID: deny.groupID))
        m.placeOnTop(block)
        #expect(m.evaluationOrder?.first == block?.id)
    }

    @Test func aSeparatorsConnectionsAreThoseItsRulesDecided() {
        let (m, allow, deny, _) = model()
        let section = m.addSeparator(name: "One", color: .blue)
        m.assign([allow.id], toSeparator: section.id)
        func connection(_ rule: Rule) -> Connection {
            Connection(app: AppIdentity(name: "curl", path: "/usr/bin/curl", signing: .apple),
                       endpoint: Endpoint(host: "example.com", ip: "203.0.113.5", port: 22, transport: .tcp),
                       direction: .outgoing, verdict: Verdict(action: rule.action, source: .rule(rule.id), reason: ""))
        }
        #expect(m.isDecided(connection(allow), bySeparator: section.id))
        #expect(!m.isDecided(connection(deny), bySeparator: section.id))
    }

    @Test func automaticSectionsFollowTheStateOfARule() {
        let (m, allow, deny, web) = model()
        var pending = web
        pending.isUnapproved = true
        pending.lifetime = .untilRestart
        m.rules = [allow, deny, pending]
        m.addAutomaticSeparator(.temporary)
        m.addAutomaticSeparator(.unapproved)
        let unapproved = m.ruleSeparators.first { $0.automatic == .unapproved }
        let temporary = m.ruleSeparators.first { $0.automatic == .temporary }
        #expect(m.ruleSeparators.holder(for: pending)?.id == unapproved?.id)
        // Nothing is put in by hand.
        m.assign([allow.id], toSeparator: temporary!.id)
        #expect(m.ruleSeparators.holder(for: allow) == nil)
        m.setSeparator(unapproved!.id, active: false)
        #expect(m.engineConfiguration.rules.first { $0.id == web.id }?.isEnabled == false)
        pending.isUnapproved = false
        #expect(m.ruleSeparators.holder(for: pending)?.id == temporary?.id)
        pending.lifetime = .forever
        #expect(m.ruleSeparators.holder(for: pending) == nil)
    }

    @Test func approvingARuleTakesItOutOfItsSectionInTheOrder() {
        let (m, allow, deny, web) = model()
        var pending = web
        pending.isUnapproved = true
        m.rules = [allow, pending, deny]
        m.setTopToBottom(true)
        m.addAutomaticSeparator(.unapproved)
        #expect(m.evaluationOrder?.last == deny.id)
        #expect(m.section(web.id) != nil)
        m.approveAllUnapproved()
        #expect(m.section(web.id) == nil)
        #expect(m.evaluationOrder?.firstIndex(of: web.id) ?? 9 < m.evaluationOrder?.firstIndex(of: deny.id) ?? 0)
    }

    @Test func neighbouringRulesOfOneApplicationFormABlock() {
        let (m, _, deny, _) = model()
        let slack = AppIdentity(name: "Slack", bundleID: "com.slack", path: "/Applications/Slack.app", signing: .apple).ref()
        func rule(_ port: UInt16, _ app: AppMatcher) -> Rule {
            Rule(action: .allow, condition: RuleCondition(app: app, port: .single(port)), groupID: deny.groupID)
        }
        let rules = [rule(1, .app(slack)), rule(2, .app(slack)), rule(3, .any), rule(4, .app(slack))]
        m.rules = rules
        let order = rules.map(\.id)
        let open = RuleRow.inOrder(m.ruleRows(suggestions: [:]), order: order, separators: [], searching: false, filtered: false,
                                   byApplication: true)
        #expect(open.map { $0.group?.isSingle } == [false, false, true, true])
        let key = open[0].group!.key
        let closed = RuleRow.inOrder(m.ruleRows(suggestions: [:]), order: order, separators: [], searching: false, filtered: false,
                                     byApplication: true, collapsedApps: [key])
        #expect(closed.count == 3)
        #expect(closed[0].movableIDs == [rules[0].id, rules[1].id])
        #expect(closed.compactMap(\.position) == [1, 3, 4])
        // Dropped above the closed block, a rule goes above its first rule, not to the end.
        m.setTopToBottom(true)
        m.evaluationOrder = order
        #expect(closed[0].movableIDs.first == rules[0].id)
    }

    @Test func aStateListDraggedInBecomesASectionItsRulesCannotLeave() {
        let (m, allow, deny, web) = model()
        var first = allow, second = web
        first.lifetime = .untilRestart
        second.lifetime = .untilRestart
        m.rules = [first, second, deny]
        m.setTopToBottom(true)
        let section = m.automaticSeparator(draggedAs: [RuleSeparator.Automatic.temporary.dragID])
        #expect(section != nil)
        #expect(m.automaticSeparator(draggedAs: [RuleSeparator.Automatic.temporary.dragID]) == section)
        #expect(m.section(first.id) == section && m.section(second.id) == section)
        let before = m.evaluationOrder
        m.moveInOrder([second.id], before: nil, separator: nil)
        #expect(m.evaluationOrder == before)
        m.assign([second.id], toSeparator: m.addSeparator(name: "Other", color: .red).id)
        #expect(m.section(second.id) == section)
        #expect(m.ruleSeparators.first { $0.name == "Other" }?.members.isEmpty == true)
    }

    @Test func anEmptySectionStaysWherePutAndItsFirstRuleGoesThere() {
        let (m, allow, deny, web) = model()
        m.setTopToBottom(true)
        m.evaluationOrder = [allow.id, web.id, deny.id]
        m.addAutomaticSeparator(.temporary)
        let section = m.ruleSeparators[0].id
        func rows() -> [UUID] {
            RuleRow.inOrder(m.ruleRows(suggestions: [:]), order: m.evaluationOrder ?? [], separators: m.ruleSeparators,
                            searching: false, filtered: false, places: m.separatorPlaces).map(\.id)
        }
        // Never placed: at the top, not at the end.
        #expect(rows().first == section)
        m.moveSeparatorBlock(section, before: web.id)
        #expect(rows() == [allow.id, section, web.id, deny.id])
        var temporary = deny
        temporary.lifetime = .untilRestart
        m.rules = [allow, temporary, web]
        #expect(m.evaluationOrder == [allow.id, deny.id, web.id])
        // Emptied again, it stays.
        m.rules = [allow, deny, web]
        #expect(rows().firstIndex(of: section) ?? 9 < rows().firstIndex(of: web.id) ?? 0)
    }
}
