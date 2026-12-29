import Foundation
import Testing
@testable import EgronCore

@Suite("Read-only store") struct ReadOnlyStoreTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var url: URL { directory.appendingPathComponent("Egron #1?.sqlite") }

    @Test func missingStoreDoesNotCreateDirectory() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        await #expect(throws: (any Error).self) { try await Store.readConfiguration(at: url) }
        await #expect(throws: (any Error).self) { try await Store.readHistory(at: url) }
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func olderStoreIsNeverMigrated() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let db = try SQLiteDatabase(path: url.path)
            for statement in Store.migrations[0] { try db.execute(statement) }
            try db.setUserVersion(1)
        }
        let before = try Data(contentsOf: url)
        await #expect(throws: SQLiteError.self) { try await Store.readConfiguration(at: url) }
        #expect(try Data(contentsOf: url) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [url.lastPathComponent])
    }

    @Test(arguments: [false, true]) func closedDatabaseStaysCheckpointed(mainFileOnly: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let db = try SQLiteDatabase(path: url.path)
            try db.execute("PRAGMA journal_mode = WAL")
            for migration in Store.migrations {
                for statement in migration { try db.execute(statement) }
            }
            try db.setUserVersion(Store.latestSchemaVersion)
            try db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        }
        let manager = FileManager.default
        if mainFileOnly {
            // Copy only the checkpointed database into a fresh directory. macOS
            // can retain both WAL sidecars after the last writer closes.
            let copy = directory.appendingPathComponent("checkpoint")
            try manager.createDirectory(at: copy, withIntermediateDirectories: false)
            try manager.copyItem(at: url, to: copy.appendingPathComponent(url.lastPathComponent))
        }
        let folder = mainFileOnly ? directory.appendingPathComponent("checkpoint") : directory
        let url = folder.appendingPathComponent(self.url.lastPathComponent)
        let files = try Set(manager.contentsOfDirectory(atPath: folder.path))
        if mainFileOnly { #expect(files == [url.lastPathComponent]) }
        let before = try Data(contentsOf: url)
        let stored = try await Store.readConfiguration(at: url)
        #expect(stored.configuration.mode == .alert)
        #expect(stored.configuration.filterEnabled)
        #expect(stored.profiles.isEmpty && stored.configuration.groups.isEmpty)
        #expect(try await Store.readHistory(at: url).isEmpty)
        #expect(try Data(contentsOf: url) == before)
        #expect(try Set(manager.contentsOfDirectory(atPath: folder.path)) == files)
    }

    @Test func readOnlyTransactionRetainsSnapshotAcrossCommits() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let writer = try SQLiteDatabase(path: url.path)
        try writer.execute("PRAGMA journal_mode = WAL")
        try writer.setUserVersion(1)
        let reader = try SQLiteDatabase(path: url.absoluteString, readOnly: true)
        try reader.execute("BEGIN")
        #expect(try reader.userVersion == 1)
        try writer.setUserVersion(2)
        #expect(try reader.userVersion == 1)
        try reader.execute("COMMIT")
        #expect(try reader.userVersion == 2)
        #expect(throws: SQLiteError.self) { try reader.setUserVersion(3) }
        #expect(try writer.userVersion == 2)
    }

    @Test func readsCommittedWALAndHonorsSettings() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = try Store(location: .file(url))
        let f = StoreTests.fixtures()
        let first = Profile(name: "First", sortOrder: -1)
        let group = AppGroup(name: "Chat", members: [Fx.slack.ref()])
        try await writer.save(groups: f.groups)
        try await writer.save(rules: f.rules)
        try await writer.save(appGroups: [group])
        try await writer.save(profiles: [first, f.profile])
        try await writer.save(blocklist: f.list)
        try await writer.saveApps([Fx.slack])
        var flow = f.flow
        flow.isLive = true
        try await writer.save(connections: [flow])
        try await writer.setSetting(StoreKey.activeProfileID, f.profile.id.uuidString)
        try await writer.setSetting(StoreKey.mode, OperatingMode.silentDeny.rawValue)
        try await writer.setSetting(StoreKey.filterEnabled, "0")
        var settings = AppSettings()
        settings.allowIncomingFromLocalNetwork = false
        settings.denyWhenNoAppToAsk = true
        try await writer.saveAppSettings(settings)
        let pause = FilterPause(until: Fx.t0.addingTimeInterval(60))
        let raw = String(decoding: try JSONEncoder().encode(pause), as: UTF8.self)
        try await writer.setSetting(StoreKey.pause, raw)

        let stored = try await Store.readConfiguration(at: url, now: Fx.t0)
        let policy = stored.configuration
        #expect(stored.apps == [Fx.slack])
        #expect(stored.profiles == [first, f.profile])
        #expect(policy.groups == f.groups && policy.appGroups == [group])
        #expect(Set(policy.rules.map(\.id)) == Set(f.rules.map(\.id)))
        #expect(policy.blocklists.first?.entries.count == f.list.entries.count)
        #expect(policy.profile == f.profile && policy.mode == .silentDeny)
        #expect(!policy.filterEnabled && !policy.allowIncomingFromLocalNetwork)
        #expect(policy.denyWhenNoAppToAsk)
        #expect(policy.pause?.until == pause.until)
        var historical = f.flow
        historical.state = .closed
        #expect(try await Store.readHistory(at: url, since: f.flow.lastSeen) == [historical])
        #expect(try await writer.loadSnapshot().connections == [flow])
        #expect(try await Store.readHistory(at: url, since: f.flow.lastSeen.addingTimeInterval(1)).isEmpty)

        try await writer.setSetting(StoreKey.activeProfileID, UUID().uuidString)
        let later = try await Store.readConfiguration(at: url, now: Fx.t0.addingTimeInterval(61))
        #expect(later.configuration.profile == first && later.configuration.pause == nil)
        #expect(try await writer.setting(StoreKey.pause) == raw)
    }
}
