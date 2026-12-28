import Foundation
import Testing
import EgronCore
@testable import EgronUI

/// Records the encrypted DNS configurations the model sends.
private final class DNSRecordingBackend: FilterBackend, @unchecked Sendable {
    let id = "dns-recording"
    let statusStream = AsyncStream.makeStream(of: FilterStatus.self).stream
    let connectionEvents = AsyncStream.makeStream(of: ConnectionEvent.self).stream
    let trafficSamples = AsyncStream.makeStream(of: TrafficSampleEvent.self).stream
    let pendingAlerts = AsyncStream.makeStream(of: PendingAlert.self).stream
    let encryptedDNSStatus = AsyncStream.makeStream(of: EncryptedDNSStatus.self).stream
    private let lock = NSLock()
    private var _applied: [EncryptedDNSConfiguration?] = []

    var applied: [EncryptedDNSConfiguration?] { lock.withLock { _applied } }
    func start() async {}
    func stop() async {}
    func apply(configuration: FilterConfiguration) async {}
    func setEnabled(_ enabled: Bool) async {}
    func resolve(alert: PendingAlert, decision: AlertDecision) async {}
    func apply(encryptedDNS: EncryptedDNSConfiguration?) async { lock.withLock { _applied.append(encryptedDNS) } }
}

@MainActor private func model(_ backend: (any FilterBackend)?) throws -> AppModel {
    let m = AppModel(store: try Store(location: .memory), backend: backend)
    m.bootstrapDefaults()
    m.isLoaded = true
    return m
}

/// Waits, for up to two seconds, until the model's fire-and-forget backend calls have delivered `count` configurations.
private func waitFor(_ count: Int, in backend: DNSRecordingBackend) async {
    for _ in 0..<200 where backend.applied.count < count { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor
@Suite("Encrypted DNS model") struct EncryptedDNSModelTests {
    @Test func offUntilTurnedOnWithUsableSettings() throws {
        let m = try model(DNSRecordingBackend())
        #expect(m.encryptedDNSConfiguration == nil && m.encryptedDNSStatus == .off)
        m.updateSettings { $0.encryptedDNS.enabled = true; $0.encryptedDNS.provider = .custom }
        #expect(m.encryptedDNSConfiguration == nil)
        #expect(m.encryptedDNSStatus == .unavailable(EncryptedDNSError.invalidAddresses.localizedText))
        m.updateSettings { $0.encryptedDNS.provider = .cloudflare }
        #expect(m.encryptedDNSConfiguration?.upstream?.host == "cloudflare-dns.com")
        #expect(m.encryptedDNSStatus == .starting)
    }

    @Test func theActiveProfilesExceptionsTravelWithTheConfiguration() throws {
        let m = try model(DNSRecordingBackend())
        m.updateSettings { $0.encryptedDNS.enabled = true }
        var profile = try #require(m.activeProfile)
        profile.dnsExceptions = ["Corp.Example.com", "not a domain/"]
        m.updateProfile(profile)
        #expect(m.encryptedDNSConfiguration?.exceptions == ["corp.example.com"])
        let other = m.addProfile(name: "Travel")
        m.switchProfile(other.id)
        #expect(m.encryptedDNSConfiguration?.exceptions == [])
    }

    @Test func changesAreSentOnceAndTurningOffSendsNil() async throws {
        let backend = DNSRecordingBackend()
        let m = try model(backend)
        m.updateSettings { $0.encryptedDNS.enabled = true }
        await waitFor(1, in: backend)
        m.updateSettings { $0.showAlerts = false }
        m.pushConfiguration()
        m.updateSettings { $0.encryptedDNS.enabled = false }
        await waitFor(3, in: backend)
        #expect(backend.applied.count == 2)
        #expect(backend.applied.first??.upstream?.host == "dns.quad9.net")
        #expect(backend.applied.last == .some(nil))
    }

    @Test func incompleteSettingsKeepTheServerInUse() async throws {
        let backend = DNSRecordingBackend()
        let m = try model(backend)
        m.updateSettings { $0.encryptedDNS.enabled = true }
        await waitFor(1, in: backend)
        m.updateSettings { $0.encryptedDNS.provider = .custom; $0.encryptedDNS.fallback = .useNetworkDNS }
        #expect(m.encryptedDNSStatus == .unavailable(EncryptedDNSError.invalidAddresses.localizedText))
        await waitFor(2, in: backend)
        #expect(backend.applied.count == 2)
        #expect(backend.applied.last??.upstream?.host == "dns.quad9.net")
        #expect(backend.applied.last??.fallback == .useNetworkDNS)
        m.updateSettings { $0.encryptedDNS.enabled = false }
        await waitFor(3, in: backend)
        #expect(backend.applied.last == .some(nil))
    }

    @Test func networkDNSIsTemporary() async throws {
        let backend = DNSRecordingBackend()
        let m = try model(backend)
        let now = Date(timeIntervalSince1970: 1_000_000)
        m.clock = { now }
        m.updateSettings { $0.encryptedDNS.enabled = true }
        m.useNetworkDNS()
        #expect(m.networkDNSUntil == now.addingTimeInterval(300))
        #expect(m.encryptedDNSStatus == .usingNetworkDNS(until: now.addingTimeInterval(300)))
        #expect(m.encryptedDNSConfiguration?.networkDNSUntil == now.addingTimeInterval(300))
        m.encryptAgain()
        #expect(m.networkDNSUntil == nil && m.encryptedDNSStatus == .starting)
        await waitFor(3, in: backend)
        #expect(backend.applied.map { $0?.networkDNSUntil } == [nil, now.addingTimeInterval(300), nil])
    }

    @Test func withoutTheExtensionItSaysSo() throws {
        let m = try model(nil)
        m.updateSettings { $0.encryptedDNS.enabled = true }
        guard case .unavailable = m.encryptedDNSStatus else { Issue.record("expected unavailable"); return }
    }
}
