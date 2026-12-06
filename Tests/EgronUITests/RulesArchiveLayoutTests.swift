import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor struct RulesArchiveLayoutTests {
    private let group = RuleGroup(name: "My Rules")

    private func rule(_ port: UInt16, _ action: RuleAction = .allow) -> Rule {
        Rule(action: action, condition: RuleCondition(port: .single(port)), groupID: group.id)
    }

    private func model(_ rules: [Rule]) -> AppModel {
        let m = AppModel.preview
        m.groups = [group]
        m.rules = rules
        return m
    }

    /// An export of three rules, read top to bottom in the order 3, 1, 2, with rule 2 in a switched off separator.
    private func export() throws -> (data: Data, rules: [Rule], separator: UUID) {
        let rules = [rule(1), rule(2), rule(3)]
        let m = model(rules)
        let separator = m.addSeparator(name: "Off", color: .red)
        m.assign([rules[1].id], toSeparator: separator.id)
        var off = m.ruleSeparators[0]
        off.isOff = true
        m.updateSeparator(off)
        m.setTopToBottom(true)
        m.evaluationOrder = [rules[2].id, rules[0].id, rules[1].id]
        return (try m.exportRulesJSON(), rules, separator.id)
    }

    @Test func replacingRestoresTheOrderAndSwitchedOffSeparators() throws {
        let (data, rules, separator) = try export()
        #expect(try RulesArchive.decode(data).version == 2)
        let m = model([rule(9)])
        let summary = try m.importRules(from: data, mode: .replace)
        #expect(m.evaluationOrder == [rules[2].id, rules[0].id, rules[1].id])
        #expect(m.ruleSeparators.map(\.id) == [separator])
        #expect(m.ruleSeparators[0].isActive == false)
        #expect(summary.evaluationNote != nil)
    }

    @Test func replacingWithAPlainExportReturnsToPrecedence() throws {
        let data = try model([rule(1)]).exportRulesJSON()
        #expect(try RulesArchive.decode(data).version == 1)
        let m = model([rule(9)])
        m.setTopToBottom(true)
        try m.importRules(from: data, mode: .replace)
        #expect(m.evaluationOrder == nil)
    }

    @Test func mergingKeepsTheFilesSequenceAndKeepsOwnRulesInPlace() throws {
        let (data, rules, separator) = try export()
        let own = rule(9)
        let m = model([own])
        m.setTopToBottom(true)
        try m.importRules(from: data, mode: .merge)
        let order = try #require(m.evaluationOrder)
        #expect(order.firstIndex(of: rules[2].id)! < order.firstIndex(of: rules[0].id)!)
        #expect(order.contains(own.id) && order.count == 4)
        #expect(m.ruleSeparators.first { $0.id == separator }?.members == [rules[1].id])
    }

    @Test func mergingUnderPrecedenceSaysTheOrderWasNotApplied() throws {
        let (data, _, _) = try export()
        let m = model([])
        let summary = try m.importRules(from: data, mode: .merge)
        #expect(m.evaluationOrder == nil)
        #expect(summary.evaluationNote != nil)
    }
}
