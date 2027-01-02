import Foundation
import SQLite3

/// Everything persisted, loaded in one go at startup.
public struct StoreSnapshot: Sendable {
    public var groups: [RuleGroup] = []
    public var rules: [Rule] = []
    public var appGroups: [AppGroup] = []
    public var profiles: [Profile] = []
    public var blocklists: [Blocklist] = []
    public var connections: [Connection] = []
    public var trafficRows: [TrafficLedger.Row] = []
    public init() {}
}

/// The last persisted policy. The extension may be enforcing a different configuration.
public struct StoredConfiguration: Sendable {
    public let configuration: RuleEngine.Configuration
    public let profiles: [Profile]
    public let apps: [AppIdentity]

    public init(configuration: RuleEngine.Configuration, profiles: [Profile], apps: [AppIdentity]) {
        self.configuration = configuration
        self.profiles = profiles
        self.apps = apps
    }
}

public enum StoreKey {
    public static let appSettings = "appSettings"
    public static let mode = "mode"
    public static let activeProfileID = "activeProfileID"
    public static let filterEnabled = "filterEnabled"
    /// Start of the local day that `Blocklist.blockedToday` counts (seconds since 1970), so the counters reset at midnight.
    public static let blockedTodayStart = "blockedTodayStart"
    public static let bootTime = "bootTime"
    /// `LoginSession.id()` as of the last launch, so "Until Logout" rules end once the user has logged out.
    public static let loginSession = "loginSession"
    /// Set once the built-in Apple Services group was created or offered, so an existing user is asked only once.
    public static let appleServicesOffered = "appleServicesOffered"
    public static let lockdown = "lockdown"
    /// The current `FilterPause` as JSON, absent when not paused.
    public static let pause = "pause"
    /// Set once the built-in Known Trackers list was created or offered, so an existing user is asked only once.
    public static let trackerListOffered = "trackerListOffered"
    /// First-run setup: the step to resume at (`OnboardingStep.rawValue`), or `finished`. Absent before setup existed.
    public static let onboarding = "onboarding"
    /// "1" once the filter was active; cleared when setup is shown again because it was removed or refused.
    public static let filterWasActive = "filterWasActive"
}

/// SQLite persistence (WAL) under `~/Library/Application Support/Egron/`. All SQL is constant text with bound
/// parameters; models are stored as JSON blobs next to the few columns that need indexing.
public actor Store {
    public enum Location: Sendable {
        case memory
        case file(URL)
    }

    /// Schema migrations, applied in order. Append only: never edit a shipped migration.
    /// Each entry runs in one transaction and bumps `PRAGMA user_version`.
    static let migrations: [[StaticString]] = [
        [
            "CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
            "CREATE TABLE rule_groups (id TEXT PRIMARY KEY, sort_order INTEGER NOT NULL, json BLOB NOT NULL)",
            "CREATE TABLE rules (id TEXT PRIMARY KEY, group_id TEXT NOT NULL, sort_order INTEGER NOT NULL, enabled INTEGER NOT NULL, json BLOB NOT NULL)",
            "CREATE INDEX rules_group ON rules(group_id)",
            "CREATE TABLE app_groups (id TEXT PRIMARY KEY, json BLOB NOT NULL)",
            "CREATE TABLE profiles (id TEXT PRIMARY KEY, sort_order INTEGER NOT NULL, json BLOB NOT NULL)",
            "CREATE TABLE blocklists (id TEXT PRIMARY KEY, sort_order INTEGER NOT NULL, enabled INTEGER NOT NULL, json BLOB NOT NULL)",
            "CREATE TABLE blocklist_entries (list_id TEXT NOT NULL REFERENCES blocklists(id) ON DELETE CASCADE, value TEXT NOT NULL, PRIMARY KEY (list_id, value)) WITHOUT ROWID",
            "CREATE TABLE connections (id TEXT PRIMARY KEY, app_id TEXT NOT NULL, host TEXT NOT NULL, country_code TEXT, action TEXT NOT NULL, connection_count INTEGER NOT NULL, bytes_in INTEGER NOT NULL, bytes_out INTEGER NOT NULL, last_seen REAL NOT NULL, json BLOB NOT NULL)",
            "CREATE INDEX connections_last_seen ON connections(last_seen)",
            "CREATE TABLE traffic_buckets (resolution INTEGER NOT NULL, bucket_start INTEGER NOT NULL, app_id TEXT NOT NULL, bytes_in INTEGER NOT NULL, bytes_out INTEGER NOT NULL, connections INTEGER NOT NULL, denied INTEGER NOT NULL, PRIMARY KEY (resolution, bucket_start, app_id)) WITHOUT ROWID",
            "CREATE TABLE apps (id TEXT PRIMARY KEY, json BLOB NOT NULL)",
        ],
        [
            // One UUID per list instead of repeating its 36 bytes on every entry. The view and triggers
            // preserve reads and writes by builds that still use the original table.
            "CREATE TABLE list_keys (key INTEGER PRIMARY KEY, list_id TEXT NOT NULL UNIQUE REFERENCES blocklists(id) ON DELETE CASCADE)",
            "INSERT INTO list_keys (list_id) SELECT id FROM blocklists",
            "CREATE TRIGGER new_list_key AFTER INSERT ON blocklists BEGIN INSERT INTO list_keys (list_id) VALUES (NEW.id); END",
            "CREATE TABLE list_values (key INTEGER NOT NULL REFERENCES list_keys(key) ON DELETE CASCADE, value TEXT NOT NULL, PRIMARY KEY (key, value)) WITHOUT ROWID",
            "INSERT INTO list_values SELECT key, value FROM blocklist_entries JOIN list_keys USING (list_id)",
            "DROP TABLE blocklist_entries",
            "CREATE VIEW blocklist_entries AS SELECT list_id, value FROM list_keys JOIN list_values USING (key)",
            "CREATE TRIGGER add_entry INSTEAD OF INSERT ON blocklist_entries BEGIN INSERT INTO list_values VALUES ((SELECT key FROM list_keys WHERE list_id = NEW.list_id), NEW.value); END",
            "CREATE TRIGGER remove_entry INSTEAD OF DELETE ON blocklist_entries BEGIN DELETE FROM list_values WHERE key = (SELECT key FROM list_keys WHERE list_id = OLD.list_id) AND value = OLD.value; END",
        ],
        [
            "CREATE TABLE policy_snapshots (id TEXT PRIMARY KEY, created REAL NOT NULL, name TEXT, rule_count INTEGER NOT NULL, policy BLOB NOT NULL)",
            "CREATE TABLE snapshot_contents (version TEXT PRIMARY KEY, entry_count INTEGER NOT NULL, entries BLOB NOT NULL)",
            "CREATE TABLE snapshot_lists (snapshot_id TEXT NOT NULL REFERENCES policy_snapshots(id) ON DELETE CASCADE, list_id TEXT NOT NULL, version TEXT NOT NULL REFERENCES snapshot_contents(version), PRIMARY KEY(snapshot_id, list_id)) WITHOUT ROWID",
            "CREATE INDEX snapshot_list_version ON snapshot_lists(version)",
        ],
    ]

    public static var latestSchemaVersion: Int { migrations.count }

    private let db: SQLiteDatabase
    private let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; e.outputFormatting = [.sortedKeys]; return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d
    }()

    public init(location: Location) throws {
        switch location {
        case .memory:
            db = try SQLiteDatabase(path: ":memory:")
        case .file(let url):
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            db = try SQLiteDatabase(path: url.path)
            try db.execute("PRAGMA journal_mode = WAL")
            try db.execute("PRAGMA synchronous = NORMAL")
        }
        try db.execute("PRAGMA foreign_keys = ON")
        try Self.migrate(db)
    }

    // Never expose a Store with mutation methods to read-only clients.
    private init(reading url: URL) throws {
        guard url.isFileURL, url.host == nil || url.host == "" else {
            throw SQLiteError(code: SQLITE_CANTOPEN, message: "Expected a local database", sql: "open")
        }
        let file = URL(fileURLWithPath: url.path).resolvingSymlinksInPath()
        #if os(macOS)
        guard (try file.resourceValues(forKeys: [.volumeIsLocalKey])).volumeIsLocal == true else {
            throw SQLiteError(code: SQLITE_CANTOPEN, message: "Expected a local database volume", sql: "open")
        }
        #endif
        let path = file.path
        let manager = FileManager.default
        // Opening a checkpointed WAL database normally can create -wal and -shm even
        // with SQLITE_OPEN_READONLY. Only use immutable mode when no journal exists.
        // A live writer requires SQLite locking and its existing WAL index.
        let attributes = try manager.attributesOfItem(atPath: path)
        let live = manager.fileExists(atPath: path + "-wal")
        guard live == manager.fileExists(atPath: path + "-shm"),
              !manager.fileExists(atPath: path + "-journal") else {
            throw SQLiteError(code: SQLITE_BUSY, message: "Database needs recovery or is changing", sql: "open")
        }
        db = try SQLiteDatabase(path: file.absoluteString + (live ? "" : "?immutable=1"), readOnly: true)
        try db.execute("BEGIN")
        guard try db.userVersion == Self.latestSchemaVersion else {
            throw SQLiteError(code: SQLITE_SCHEMA, message: "Incompatible database version", sql: "PRAGMA user_version")
        }
        if !live { checkpoint = (path, attributes[.modificationDate] as? Date) }
    }

    private var checkpoint: (path: String, date: Date?)?

    private func finishRead() throws {
        try db.execute("COMMIT")
        if let checkpoint {
            let manager = FileManager.default
            let attributes = try manager.attributesOfItem(atPath: checkpoint.path)
            guard !manager.fileExists(atPath: checkpoint.path + "-wal"),
                  attributes[.modificationDate] as? Date == checkpoint.date else {
                throw SQLiteError(code: SQLITE_BUSY, message: "Database changed during read", sql: "snapshot")
            }
        }
    }

    public static func readConfiguration(at url: URL = defaultURL(), now: Date = Date()) async throws -> StoredConfiguration {
        try await Store(reading: url).storedConfiguration(now: now)
    }

    private func storedConfiguration(now: Date) throws -> StoredConfiguration {
        let snapshot = try loadPolicy()
        let id = try setting(StoreKey.activeProfileID).flatMap(UUID.init(uuidString:))
        let profile = snapshot.profiles.first { $0.id == id } ?? snapshot.profiles.first
        let mode = try setting(StoreKey.mode).flatMap(OperatingMode.init(rawValue:)) ?? .alert
        let pause = try setting(StoreKey.pause).flatMap { raw in
            try? JSONDecoder().decode(FilterPause.self, from: Data(raw.utf8))
        }
        let appSettings = try loadAppSettings()
        let configuration = try RuleEngine.Configuration(
            rules: snapshot.rules, groups: snapshot.groups, blocklists: snapshot.blocklists, appGroups: snapshot.appGroups,
            profile: profile, mode: mode, filterEnabled: setting(StoreKey.filterEnabled) != "0",
            allowIncomingFromLocalNetwork: appSettings.allowIncomingFromLocalNetwork,
            pause: pause?.isCurrent(at: now) == true ? pause : nil, lockdown: setting(StoreKey.lockdown) == "1",
            denyWhenNoAppToAsk: appSettings.deniesWhenNoAppToAsk)
        let apps = try loadApps()
        try finishRead()
        return StoredConfiguration(configuration: configuration, profiles: snapshot.profiles, apps: apps)
    }

    public static func readHistory(at url: URL = defaultURL(), since: Date? = nil) async throws -> [Connection] {
        try await Store(reading: url).storedHistory(since: since ?? .distantPast)
    }

    private func storedHistory(since: Date) throws -> [Connection] {
        var rows = try loadConnections(since: since)
        try finishRead()
        // Match AppModel.load(): historical rows cannot establish that a flow is still live.
        for i in rows.indices {
            rows[i].isLive = false
            if rows[i].state == .established || rows[i].state == .datagram { rows[i].state = .closed }
        }
        return rows
    }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support")
        return base.appendingPathComponent("Egron", isDirectory: true).appendingPathComponent("egron.sqlite")
    }

    private static func migrate(_ db: SQLiteDatabase) throws {
        let current = try db.userVersion
        guard current < migrations.count else { return }
        for version in current..<migrations.count {
            try db.transaction {
                for stmt in migrations[version] { try db.execute(stmt) }
                try db.setUserVersion(version + 1)
            }
        }
    }

    public var schemaVersion: Int { (try? db.userVersion) ?? 0 }

    public func setting(_ key: String) throws -> String? {
        try db.query("SELECT value FROM settings WHERE key = ?", [.text(key)]) { $0.text(0) }.first
    }

    public func setSetting(_ key: String, _ value: String) throws {
        try db.run("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                   [.text(key), .text(value)])
    }

    public func loadAppSettings() throws -> AppSettings {
        guard let s = try setting(StoreKey.appSettings), let d = s.data(using: .utf8),
              let v = try? decoder.decode(AppSettings.self, from: d) else { return AppSettings() }
        return v
    }

    public func saveAppSettings(_ settings: AppSettings) throws {
        try setSetting(StoreKey.appSettings, String(decoding: try encoder.encode(settings), as: UTF8.self))
    }

    private func loadPolicy() throws -> StoreSnapshot {
        var s = StoreSnapshot()
        s.groups = try db.query("SELECT json FROM rule_groups ORDER BY sort_order, rowid", []) { try decoder.decode(RuleGroup.self, from: $0.data(0)) }
        s.rules = try db.query("SELECT json FROM rules ORDER BY group_id, sort_order, rowid", []) { try decoder.decode(Rule.self, from: $0.data(0)) }
        s.appGroups = try db.query("SELECT json FROM app_groups ORDER BY rowid", []) { try decoder.decode(AppGroup.self, from: $0.data(0)) }
        s.profiles = try db.query("SELECT json FROM profiles ORDER BY sort_order, rowid", []) { try decoder.decode(Profile.self, from: $0.data(0)) }
        var lists = try db.query("SELECT json FROM blocklists ORDER BY sort_order, rowid", []) { try decoder.decode(Blocklist.self, from: $0.data(0)) }
        for i in lists.indices {
            let id = lists[i].id.uuidString
            lists[i].entries = try db.compactQuery("SELECT value FROM blocklist_entries WHERE list_id = ? ORDER BY value", [.text(id)]) {
                BlocklistEntry($0.text(0))
            }
        }
        s.blocklists = lists
        return s
    }

    /// History is not worth losing the rules for, so a row that cannot be decoded is skipped.
    private func loadConnections(since connectionsSince: Date) throws -> [Connection] {
        try db.compactQuery("SELECT json FROM connections WHERE last_seen >= ? ORDER BY last_seen DESC", [.date(connectionsSince)]) {
            try? decoder.decode(Connection.self, from: $0.data(0))
        }
    }

    public func loadSnapshot(connectionsSince: Date = .distantPast) throws -> StoreSnapshot {
        var s = try loadPolicy()
        s.connections = try loadConnections(since: connectionsSince)
        s.trafficRows = try db.query("SELECT resolution, bucket_start, app_id, bytes_in, bytes_out, connections, denied FROM traffic_buckets", []) { r in
            TrafficLedger.Row(resolution: TrafficResolution(rawValue: Int(r.int(0))) ?? .minute, bucketStart: Int(r.int(1)), appID: r.text(2),
                              cell: .init(bytesIn: UInt64(max(0, r.int(3))), bytesOut: UInt64(max(0, r.int(4))), connections: Int(r.int(5)), denied: Int(r.int(6))))
        }
        return s
    }

    /// The apps seen in history. A row that cannot be decoded is skipped.
    public func loadApps() throws -> [AppIdentity] {
        try db.compactQuery("SELECT json FROM apps", []) { try? decoder.decode(AppIdentity.self, from: $0.data(0)) }
    }

    public func saveApps(_ apps: [AppIdentity]) throws {
        try db.transaction {
            try db.runMany("INSERT INTO apps (id, json) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET json = excluded.json", apps) { a in
                [.text(a.id), .blob(try encoder.encode(a))]
            }
        }
    }

    // MARK: - Rules & groups

    public func save(rules: [Rule]) throws {
        try db.transaction { try write(rules: rules) }
    }

    private func write(rules: [Rule]) throws {
        try db.runMany("INSERT INTO rules (id, group_id, sort_order, enabled, json) VALUES (?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET group_id = excluded.group_id, sort_order = excluded.sort_order, enabled = excluded.enabled, json = excluded.json", rules) { r in
            [.text(r.id.uuidString), .text(r.groupID.uuidString), .int(r.sortOrder), .bool(r.isEnabled), .blob(try encoder.encode(r))]
        }
    }

    public func deleteRules(ids: [UUID]) throws {
        try db.transaction { for id in ids { try db.run("DELETE FROM rules WHERE id = ?", [.text(id.uuidString)]) } }
    }

    public func save(groups: [RuleGroup]) throws {
        try db.transaction { try write(groups: groups) }
    }

    private func write(groups: [RuleGroup]) throws {
        for g in groups {
            try db.run("INSERT INTO rule_groups (id, sort_order, json) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET sort_order = excluded.sort_order, json = excluded.json",
                       [.text(g.id.uuidString), .int(g.sortOrder), .blob(try encoder.encode(g))])
        }
    }

    public func deleteGroup(id: UUID) throws {
        try db.transaction {
            try db.run("DELETE FROM rules WHERE group_id = ?", [.text(id.uuidString)])
            try db.run("DELETE FROM rule_groups WHERE id = ?", [.text(id.uuidString)])
        }
    }

    public func save(appGroups: [AppGroup]) throws {
        try db.transaction { try write(appGroups: appGroups) }
    }

    private func write(appGroups: [AppGroup]) throws {
        for g in appGroups {
            try db.run("INSERT INTO app_groups (id, json) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET json = excluded.json",
                       [.text(g.id.uuidString), .blob(try encoder.encode(g))])
        }
    }

    public func deleteAppGroup(id: UUID) throws { try db.run("DELETE FROM app_groups WHERE id = ?", [.text(id.uuidString)]) }

    public func save(profiles: [Profile]) throws {
        try db.transaction { try write(profiles: profiles) }
    }

    private func write(profiles: [Profile]) throws {
        for p in profiles {
            try db.run("INSERT INTO profiles (id, sort_order, json) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET sort_order = excluded.sort_order, json = excluded.json",
                       [.text(p.id.uuidString), .int(p.sortOrder), .blob(try encoder.encode(p))])
        }
    }

    public func deleteProfile(id: UUID) throws { try db.run("DELETE FROM profiles WHERE id = ?", [.text(id.uuidString)]) }

    public func save(blocklist list: Blocklist, replacingEntries: Bool = true) throws {
        try db.transaction { try write(blocklist: list, replacingEntries: replacingEntries) }
    }

    private func write(blocklist list: Blocklist, replacingEntries: Bool = true) throws {
        var meta = list
        meta.entries = []
        let json = try encoder.encode(meta)
        try db.run("INSERT INTO blocklists (id, sort_order, enabled, json) VALUES (?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET sort_order = excluded.sort_order, enabled = excluded.enabled, json = excluded.json",
                   [.text(list.id.uuidString), .int(list.sortOrder), .bool(list.isEnabled), .blob(json)])
        if replacingEntries {
            guard let key = try db.query("SELECT key FROM list_keys WHERE list_id = ?", [.text(list.id.uuidString)], { $0.int(0) }).first else {
                throw SQLiteError(code: SQLITE_CORRUPT, message: "Missing blocklist key", sql: "list_keys")
            }
            try db.run("DELETE FROM list_values WHERE key = ?", [.int(key)])
            try db.runMany("INSERT OR IGNORE INTO list_values (key, value) VALUES (?, ?)", list.entries) {
                [.int(key), .text($0.value)]
            }
        }
    }

    public func deleteBlocklist(id: UUID) throws { try db.run("DELETE FROM blocklists WHERE id = ?", [.text(id.uuidString)]) }

    // MARK: - Connections & traffic

    public func save(connections: [Connection]) throws {
        try db.transaction {
            try db.runMany("INSERT INTO connections (id, app_id, host, country_code, action, connection_count, bytes_in, bytes_out, last_seen, json) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET action = excluded.action, connection_count = excluded.connection_count, bytes_in = excluded.bytes_in, bytes_out = excluded.bytes_out, last_seen = excluded.last_seen, country_code = excluded.country_code, json = excluded.json", connections) { c in
                [.text(c.id), .text(c.app.id), .text(c.endpoint.displayHost), .optionalText(c.endpoint.geo?.countryCode),
                 .text(c.verdict.action.rawValue), .int(c.connectionCount), .int(Int64(clamping: c.bytesReceived)),
                 .int(Int64(clamping: c.bytesSent)), .date(c.lastSeen), .blob(try encoder.encode(c))]
            }
        }
    }

    public func connectionCount() throws -> Int {
        Int(try db.query("SELECT COUNT(*) FROM connections", []) { $0.int(0) }.first ?? 0)
    }

    public func save(trafficRows rows: [TrafficLedger.Row]) throws {
        try db.transaction {
            try db.runMany("INSERT INTO traffic_buckets (resolution, bucket_start, app_id, bytes_in, bytes_out, connections, denied) VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(resolution, bucket_start, app_id) DO UPDATE SET bytes_in = excluded.bytes_in, bytes_out = excluded.bytes_out, connections = excluded.connections, denied = excluded.denied", rows) { r in
                [.int(r.resolution.rawValue), .int(r.bucketStart), .text(r.appID), .int(Int64(clamping: r.cell.bytesIn)),
                 .int(Int64(clamping: r.cell.bytesOut)), .int(r.cell.connections), .int(r.cell.denied)]
            }
        }
    }

    /// Removes connection history and traffic aggregates. Rules, profiles and blocklists are untouched.
    public func clearHistory() throws {
        try db.transaction {
            try db.run("DELETE FROM connections")
            try db.run("DELETE FROM traffic_buckets")
        }
    }

    public func pruneHistory(now: Date, connectionRetentionDays: Int, ledgerCutoffs: [TrafficResolution: Int]) throws {
        let cutoff = now.addingTimeInterval(-Double(max(1, connectionRetentionDays)) * 86_400)
        try db.transaction {
            try db.run("DELETE FROM connections WHERE last_seen < ?", [.date(cutoff)])
            for (res, start) in ledgerCutoffs {
                try db.run("DELETE FROM traffic_buckets WHERE resolution = ? AND bucket_start < ?", [.int(res.rawValue), .int(start)])
            }
        }
    }

    // MARK: - Whole-database operations

    /// Commit a refresh as one snapshot. A failed write must not leave a half-updated group.
    public func saveFirewall(group: RuleGroup, rules: [Rule], blocklist: Blocklist?) throws {
        try db.transaction {
            try write(groups: [group])
            try db.run("DELETE FROM rules WHERE group_id = ?", [.text(group.id.uuidString)])
            try write(rules: rules)
            if let blocklist { try write(blocklist: blocklist) }
        }
    }

    /// Profile membership and owned lists determine which rules apply. Commit them with the new groups.
    public func replaceRules(groups: [RuleGroup], rules: [Rule], appGroups: [AppGroup],
                             profiles: [Profile], removingBlocklists: Set<UUID>,
                             previous: PolicySnapshot? = nil, at now: Date = Date()) throws {
        try db.transaction {
            if let previous { try writeSnapshot(previous, name: nil, at: now) }
            for id in removingBlocklists { try deleteBlocklist(id: id) }
            try write(profiles: profiles)
            try db.run("DELETE FROM rules")
            try db.run("DELETE FROM rule_groups")
            try db.run("DELETE FROM app_groups")
            try write(groups: groups)
            try write(rules: rules)
            try write(appGroups: appGroups)
        }
    }

    // MARK: - Local recovery

    public func policySnapshots() throws -> [PolicySnapshotInfo] {
        try db.query("SELECT id, created, name, rule_count FROM policy_snapshots ORDER BY created DESC, rowid DESC") {
            PolicySnapshotInfo(id: $0.text(0), created: $0.date(1), name: $0.optionalText(2), rules: Int($0.int(3)))
        }
    }

    public func saveSnapshot(_ policy: PolicySnapshot, name: String?, at now: Date) throws {
        try db.transaction { try writeSnapshot(policy, name: name, at: now) }
    }

    private func writeSnapshot(_ policy: PolicySnapshot, name: String?, at now: Date) throws {
        let id = UUID().uuidString
        var metadata = policy
        metadata.removeTransientData(at: now)
        for i in metadata.blocklists.indices { metadata.blocklists[i].entries = [] }
        try db.run("INSERT INTO policy_snapshots VALUES (?, ?, ?, ?, ?)",
                   [.text(id), .date(now), .optionalText(name), .int(metadata.rules.count), .blob(try encoder.encode(metadata))])
        // Share immutable contents by the same version the filter uses. A rule edit
        // need not even walk the entries of a list already present in another snapshot.
        for list in policy.blocklists {
            let key = "\(list.id):\(list.updatedAt.timeIntervalSince1970.bitPattern):\(list.entryCount)"
            if try db.query("SELECT 1 FROM snapshot_contents WHERE version = ?", [.text(key)], { $0.int(0) }).isEmpty {
                let values = list.entries.lazy.map(\.value).joined(separator: "\n")
                try db.run("INSERT INTO snapshot_contents VALUES (?, ?, ?)", [.text(key), .int(list.entryCount), .blob(Data(values.utf8))])
            }
            try db.run("INSERT INTO snapshot_lists VALUES (?, ?, ?)", [.text(id), .text(list.id.uuidString), .text(key)])
        }
    }

    public func deleteSnapshot(_ id: String) throws {
        try db.transaction {
            try db.run("DELETE FROM policy_snapshots WHERE id = ?", [.text(id)])
            try db.run("DELETE FROM snapshot_contents WHERE NOT EXISTS (SELECT 1 FROM snapshot_lists WHERE snapshot_lists.version = snapshot_contents.version)")
        }
    }

    public func readSnapshot(_ id: String, at now: Date) throws -> PolicySnapshot {
        guard let data = try db.query("SELECT policy FROM policy_snapshots WHERE id = ?", [.text(id)], { $0.data(0) }).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        var policy = try decoder.decode(PolicySnapshot.self, from: data)
        try policy.validate()
        for i in policy.blocklists.indices {
            let listID = policy.blocklists[i].id.uuidString
            let rows = try db.query("SELECT entry_count, entries FROM snapshot_lists JOIN snapshot_contents USING(version) WHERE snapshot_id = ? AND list_id = ?",
                                    [.text(id), .text(listID)]) { ($0.int(0), $0.data(1)) }
            guard let (count, bytes) = rows.first, let text = String(data: bytes, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
            let entries = try text.split(separator: "\n").map { line in
                guard let entry = BlocklistEntry(String(line)) else { throw CocoaError(.fileReadCorruptFile) }
                return entry
            }
            guard entries.count == count else { throw CocoaError(.fileReadCorruptFile) }
            policy.blocklists[i].entries = entries
        }
        policy.removeTransientData(at: now)
        return policy
    }

    /// Commit the recovery point and all related policy tables together. Leave traffic,
    /// app settings, filter state, Lockdown and pause untouched.
    public func restorePolicy(_ policy: PolicySnapshot, replacing previous: PolicySnapshot, at now: Date,
                              beforeCommit: @escaping @MainActor @Sendable () throws -> Void,
                              afterCommit: @escaping @MainActor @Sendable () -> Void) throws {
        try policy.validate()
        try db.transaction(beforeCommit: beforeCommit, afterCommit: afterCommit) {
            try writeSnapshot(previous, name: nil, at: now)
            try db.run("DELETE FROM rules")
            try db.run("DELETE FROM rule_groups")
            try db.run("DELETE FROM app_groups")
            try db.run("DELETE FROM profiles")
            try write(groups: policy.groups)
            try write(appGroups: policy.appGroups)
            try write(profiles: policy.profiles)
            try write(rules: policy.rules)
            let keep = Set(policy.blocklists.map(\.id))
            let current = try db.query("SELECT json FROM blocklists") { try decoder.decode(Blocklist.self, from: $0.data(0)) }
            for list in current where !keep.contains(list.id) { try deleteBlocklist(id: list.id) }
            let versions = Set(previous.blocklists.map(\.version))
            let stored = Dictionary(current.map { ($0.id, $0.updatedAt) }, uniquingKeysWith: { first, _ in first })
            for list in policy.blocklists {
                try write(blocklist: list, replacingEntries: stored[list.id] != list.updatedAt || !versions.contains(list.version))
            }
            try setSetting(StoreKey.activeProfileID, policy.activeProfileID?.uuidString ?? "")
            try setSetting(StoreKey.mode, policy.mode.rawValue)
        }
    }
}
