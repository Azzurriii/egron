import Testing
import Foundation
@testable import EgronCore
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

    @Test func commitFailureLeavesRunningPolicySelectionAndFilterUntouched() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let store = try Store(location: .file(url))
        let seed = TrackerModelTests().model(store)
        await seed.start()
        seed.saveRecoveryPoint(name: "Before")
        let snapshot = try #require(try await seed.snapshots().first)
        let group = try #require(seed.defaultGroup)
        let rule = try #require(seed.addRule(Rule(action: .deny, condition: RuleCondition(), groupID: group.id)))
        seed.setMode(.silentDeny)
        await seed.stop()

        let backend = ConfigurationBackend()
        let model = AppModel(store: store, backend: backend)
        model.watchesNetwork = false
        model.loginItem = NoLoginItem()
        await model.start()
        model.selectedRuleID = rule.id
        let sent = backend.applied.count

        // Every statement succeeds. Only COMMIT detects the deferred violation.
        let db = try SQLiteDatabase(path: url.path)
        try db.execute("CREATE TABLE invalid_restore (missing TEXT REFERENCES rule_groups(id) DEFERRABLE INITIALLY DEFERRED)")
        try db.execute("CREATE TRIGGER fail_restore AFTER INSERT ON rule_groups BEGIN INSERT INTO invalid_restore VALUES ('missing'); END")
        do {
            try await model.restoreSnapshot(snapshot.id)
            Issue.record("Restore succeeded despite a failed commit")
        } catch let error as SQLiteError {
            #expect(error.sql == "COMMIT")
        }
        try db.execute("DROP TRIGGER fail_restore")
        await model.flushPersistence()
        #expect(model.mode == .silentDeny && model.rule(id: rule.id)?.action == .deny)
        #expect(model.selectedRuleID == rule.id)
        #expect(backend.applied.count == sent)
        #expect(model.persistenceRetry == nil && !model.persistenceUnavailable)
        #expect(try await store.policySnapshots().count == 1)
        #expect(try await store.setting(StoreKey.mode) == OperatingMode.silentDeny.rawValue)
        #expect(try await store.loadSnapshot().rules.contains { $0.id == rule.id })

        // Only a new explicit restore may publish the replacement.
        try await model.restoreSnapshot(snapshot.id)
        await model.stop()
        #expect(model.mode == .alert && model.rule(id: rule.id) == nil)
        #expect(try await store.policySnapshots().count == 2)
        #expect(try await store.setting(StoreKey.mode) == OperatingMode.alert.rawValue)
    }

    @Test func editWhileRestoreWaitsWinsAndRollsBackTheRestore() async throws {
        let store = try Store(location: .memory)
        let model = TrackerModelTests().model(store)
        await model.start()
        model.saveRecoveryPoint(name: "Before")
        let snapshot = try #require(try await model.snapshots().first)
        model.applyPersist = { [weak model] op, store in
            if case .setting("pending", _) = op { model?.setMode(.silentDeny) }
            try await op.apply(to: store)
        }
        model.persist(.setting("pending", "1"))
        await #expect(throws: CocoaError.self) { try await model.restoreSnapshot(snapshot.id) }
        await model.stop()
        #expect(model.mode == .silentDeny)
        #expect(try await store.setting(StoreKey.mode) == OperatingMode.silentDeny.rawValue)
        #expect(try await store.policySnapshots().count == 1)
    }
}
