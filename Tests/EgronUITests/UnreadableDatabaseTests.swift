import Foundation
import Testing
@testable import EgronCore
@testable import EgronUI

/// Records what the app sends to the filter.
private final class ConfigurationBackend: FilterBackend, @unchecked Sendable {
    let id = "configuration"
    let statusStream = AsyncStream.makeStream(of: FilterStatus.self).stream
    let connectionEvents = AsyncStream.makeStream(of: ConnectionEvent.self).stream
    let trafficSamples = AsyncStream.makeStream(of: TrafficSampleEvent.self).stream
    let pendingAlerts = AsyncStream.makeStream(of: PendingAlert.self).stream
    private let lock = NSLock()
    private var _applied: [FilterConfiguration] = []
    private var _encryptedDNS = 0

    var applied: [FilterConfiguration] { lock.withLock { _applied } }
    var encryptedDNSChanges: Int { lock.withLock { _encryptedDNS } }
    private var _started = false
    var started: Bool { lock.withLock { _started } }
    func start() async { lock.withLock { _started = true } }
    func stop() async {}
    func apply(configuration: FilterConfiguration) async { lock.withLock { _applied.append(configuration) } }
    func apply(encryptedDNS: EncryptedDNSConfiguration?) async { lock.withLock { _encryptedDNS += 1 } }
    private var _switches: [Bool] = []
    var switches: [Bool] { lock.withLock { _switches } }
    func setEnabled(_ enabled: Bool) async { lock.withLock { _switches.append(enabled) } }
    func resolve(alert: PendingAlert, decision: AlertDecision) async {}
}

@MainActor
@Suite("Unreadable database") struct UnreadableDatabaseTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("egron-unreadable-\(UUID().uuidString)")
    private var url: URL { folder.appendingPathComponent("egron.sqlite") }

    private func launch(_ model: AppModel) async {
        model.watchesNetwork = false; model.loginItem = NoLoginItem()
        await model.start()
    }

    /// Starts on the saved database, and returns the model with what it sent.
    private func launch() async throws -> (AppModel, ConfigurationBackend) {
        let backend = ConfigurationBackend()
        let model = AppModel(store: try Store(location: .file(url)), backend: backend)
        await launch(model)
        return (model, backend)
    }

    /// A user in Silent Allow with one deny rule, and Lockdown on.
    private func seed() async throws -> Rule {
        let (m, _) = try await launch()
        m.setMode(.silentAllow)
        let rule = try #require(m.addRule(Rule(action: .deny, condition: RuleCondition(server: .host("ads.example")), groupID: m.defaultGroup!.id)))
        m.persist(.setting(StoreKey.lockdown, "1"))
        await m.stop()
        return rule
    }

    private func execute(_ sql: StaticString) throws { try SQLiteDatabase(path: url.path).execute(sql) }

    @Test func unreadableHistoryDoesNotAffectTheRules() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let rule = try await seed()
        try execute("INSERT INTO connections VALUES ('bad', 'x', 'h', NULL, 'allow', 1, 0, 0, 9999999999, x'7b7d')")
        try execute("INSERT INTO apps (id, json) VALUES ('bad', x'7b7d')")

        let (m, backend) = try await launch()
        await m.stop()
        let sent = try #require(backend.applied.last)
        #expect(sent.rules.contains { $0.id == rule.id } && sent.mode == .silentAllow && sent.lockdown)
        #expect(m.lastError == nil && m.databaseError == nil)
    }

    @Test func unreadableRulesLeaveTheFilterAndTheDatabaseAlone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let rule = try await seed()
        try execute("INSERT INTO rules (id, group_id, sort_order, enabled, json) VALUES ('bad', 'g', 0, 1, x'7b7d')")

        let (m, backend) = try await launch()
        #expect(m.isLoaded && m.lastError?.title == "Can’t open the Egron database")
        m.lastError = nil
        #expect(m.groups.isEmpty && m.profiles.isEmpty)
        #expect(m.addRule(Rule(action: .allow, condition: RuleCondition(), groupID: rule.groupID)) == nil)
        #expect(m.rules.isEmpty)
        m.setMode(.silentDeny)
        #expect(m.mode == .alert)
        m.pauseProtection(for: nil)
        #expect(m.pause == nil)
        #expect(m.lastError == m.databaseError && m.lastError != nil)
        m.status = .active
        m.setLockdown(true)
        #expect(!m.lockdown)
        m.setFilterEnabled(false)
        #expect(backend.switches.isEmpty)
        await m.stop()
        #expect(!backend.started && backend.switches.isEmpty && backend.applied.isEmpty && backend.encryptedDNSChanges == 0)

        // Once the row is gone, everything is as it was.
        try execute("DELETE FROM rules WHERE id = 'bad'")
        let (n, later) = try await launch()
        await n.stop()
        let sent = try #require(later.applied.last)
        #expect(sent.rules.contains { $0.id == rule.id } && sent.mode == .silentAllow && sent.lockdown && sent.filterEnabled)
        #expect(n.groups.count { $0.name == "My Rules" } == 1 && n.profiles.count == 1)
        #expect(n.activeProfile?.enabledGroupIDs.contains(rule.groupID) == true)
    }

    @Test func aDatabaseThatCannotBeOpenedLeavesTheFilterAlone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("this is not a database, but it is long enough to look like a header".utf8).write(to: url)
        let backend = ConfigurationBackend()
        let m = AppModel.live(databaseURL: url, backend: backend)
        await launch(m)
        await m.stop()
        #expect(m.lastError?.title == "Can’t open the Egron database")
        #expect(!backend.started && backend.switches.isEmpty && backend.applied.isEmpty && backend.encryptedDNSChanges == 0)
    }

    @Test func unreadableRulesDoNotEnableADisabledFilter() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let (m, _) = try await launch()
        m.setFilterEnabled(false)
        await m.stop()
        try execute("INSERT INTO rules (id, group_id, sort_order, enabled, json) VALUES ('bad', 'g', 0, 1, x'7b7d')")
        let (n, backend) = try await launch()
        await n.stop()
        #expect(backend.switches.isEmpty)
    }
}
