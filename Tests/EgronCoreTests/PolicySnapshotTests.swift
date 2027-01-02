import Testing
import Foundation
@testable import EgronCore

struct PolicySnapshotTests {
    private func policy(_ list: Blocklist) -> PolicySnapshot {
        var profile = Fx.profileAll
        profile.isFallback = true
        profile.enabledBlocklistIDs = [list.id]
        var rule = Fx.rule(.deny)
        rule.matchCount = 12
        rule.lastMatchedAt = Fx.t0
        return PolicySnapshot(rules: [rule, Fx.rule(.allow, lifetime: .untilLogout), Fx.rule(.allow, lifetime: .untilRestart),
                                      Fx.rule(.allow, lifetime: .untilQuit), Fx.rule(.allow, lifetime: .until(Fx.t0.addingTimeInterval(10)))],
                              groups: [Fx.group], appGroups: [], profiles: [profile], activeProfileID: profile.id,
                              mode: .silentDeny, blocklists: [list])
    }

    @Test func sharingDeletionAndCorruptContents() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let store = try Store(location: .file(url))
        let db = try SQLiteDatabase(path: url.path)
        let saved = policy(Fx.blocklist(["*.example.com", "10.0.0.0/8"]))
        try await store.saveSnapshot(saved, name: "Office", at: Fx.t0)
        try await store.saveSnapshot(saved, name: nil, at: Fx.t0)
        let rows = try await store.policySnapshots()
        #expect(rows.count == 2)
        #expect(try db.query("SELECT COUNT(*) FROM snapshot_contents") { $0.int(0) } == [1])
        try await store.deleteSnapshot(rows[0].id)
        let loaded = try await store.readSnapshot(rows[1].id, at: Fx.t0.addingTimeInterval(60))
        #expect(loaded.rules.count == 1 && loaded.rules.first?.matchCount == 0 && loaded.rules.first?.lastMatchedAt == nil)
        #expect(loaded.blocklists.first?.entries == saved.blocklists.first?.entries)
        try db.run("UPDATE snapshot_contents SET entries = ?", [.blob(Data("other.example".utf8))])
        await #expect(throws: CocoaError.self) { try await store.readSnapshot(rows[1].id, at: Fx.t0) }
        try await store.deleteSnapshot(rows[1].id)
        #expect(try db.query("SELECT COUNT(*) FROM snapshot_contents") { $0.int(0) } == [0])
    }

    @Test func failedRestoreRollsBackEveryTableAndRecoveryPoint() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let store = try Store(location: .file(url))
        let old = policy(Fx.blocklist(["old.example"]))
        let new = policy(Fx.blocklist(["new.example"]))
        try await store.save(groups: old.groups)
        try await store.save(rules: old.rules)
        try await store.save(profiles: old.profiles)
        try await store.save(blocklist: old.blocklists[0])
        let db = try SQLiteDatabase(path: url.path)
        try db.execute("CREATE TRIGGER fail BEFORE INSERT ON settings BEGIN SELECT RAISE(ABORT, 'full'); END")
        await #expect(throws: SQLiteError.self) { try await store.restorePolicy(new, replacing: old, at: Fx.t0, beforeCommit: {},
                                          afterCommit: { Issue.record("Published a failed restore") }) }
        let state = try await store.loadSnapshot()
        #expect(state.blocklists.map(\.id) == old.blocklists.map(\.id))
        #expect(state.rules.map(\.id) == old.rules.map(\.id))
        #expect(state.profiles == old.profiles)
        #expect(try await store.policySnapshots().isEmpty)
    }
}
