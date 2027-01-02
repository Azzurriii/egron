import Testing
import Foundation
import EgronCore
@testable import EgronUI

@MainActor struct PolicyRecoveryTests {
    @Test func replaceRestoreAndUndoSurviveRestart() async throws {
        let store = try Store(location: .memory)
        let m = TrackerModelTests().model(store)
        await m.start()
        let original = m.addGroup(name: "Office")
        let rule = Rule(action: .deny, condition: RuleCondition(server: .host("private.example")), groupID: original.id)
        m.addRule(rule)
        m.setMode(.silentDeny)
        let replacement = RuleGroup(name: "New")
        let data = try RulesArchive(groups: [replacement], rules: []).encoded()
        _ = try m.importRules(from: data, mode: .replace)
        let recovery = try #require(try await m.snapshots().first)
        #expect(recovery.name == nil && m.rules.isEmpty)
        m.setMode(.alert)
        m.lockdown = true
        try await m.restoreSnapshot(recovery.id)
        #expect(m.lockdown && m.mode == .silentDeny)
        #expect(m.activeProfile?.enabledGroupIDs.contains(original.id) == true)
        await m.stop()
        let reopened = TrackerModelTests().model(store)
        await reopened.start()
        #expect(reopened.rule(id: rule.id)?.action == .deny && reopened.mode == .silentDeny)
        let undo = try #require(try await reopened.snapshots().first)
        #expect(undo.id != recovery.id)
        try await reopened.restoreSnapshot(undo.id)
        #expect(reopened.groups.map(\.id) == [replacement.id] && reopened.mode == .alert)
        await reopened.stop()
    }
}
