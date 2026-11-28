import Foundation
import Testing
import EgronCore
@testable import EgronUI

/// Test inputs only: a license service that answers from a script, and a vault in memory instead of the keychain.
final class ScriptedLicenseService: LicenseService, @unchecked Sendable {
    private let lock = NSLock()
    private var _activate: Result<LicenseRecord, LicenseError> = .failure(.invalidKey)
    private var _validate: Result<Void, LicenseError> = .success(())
    private var _deactivate: Result<Void, LicenseError> = .success(())
    private var _calls: [String] = []

    func onActivate(_ r: Result<LicenseRecord, LicenseError>) { lock.withLock { _activate = r } }
    func onValidate(_ r: Result<Void, LicenseError>) { lock.withLock { _validate = r } }
    func onDeactivate(_ r: Result<Void, LicenseError>) { lock.withLock { _deactivate = r } }
    var calls: [String] { lock.withLock { _calls } }

    func activate(key: String, deviceLabel: String, now: Date) async throws(LicenseError) -> LicenseRecord {
        let r = lock.withLock { _calls.append("activate \(key)"); return _activate }
        return try r.get()
    }
    func validate(_ record: LicenseRecord, now: Date) async throws(LicenseError) -> LicenseRecord {
        let r = lock.withLock { _calls.append("validate"); return _validate }
        try r.get()
        var updated = record
        updated.lastValidatedAt = now
        return updated
    }
    func deactivate(_ record: LicenseRecord) async throws(LicenseError) {
        let r = lock.withLock { _calls.append("deactivate"); return _deactivate }
        try r.get()
    }
}

final class MemoryLicenseVault: LicenseVault, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: LicenseRecord?
    init(_ record: LicenseRecord? = nil) { stored = record }
    func load() -> LicenseRecord? { lock.withLock { stored } }
    func save(_ record: LicenseRecord) throws { lock.withLock { stored = record } }
    func remove() throws { lock.withLock { stored = nil } }
}

@MainActor
@Suite("Egron Pro license") struct LicenseModelTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static func record(validated: Date = now) -> LicenseRecord {
        LicenseRecord(key: "EGRON-KEY", displayKey: "****-KEY", activationID: "act-1", deviceLabel: "Mac", customerEmail: nil,
                      activatedAt: validated, lastValidatedAt: validated)
    }

    func model(_ vault: MemoryLicenseVault, _ service: ScriptedLicenseService) -> AppModel {
        let m = AppModel.preview
        m.clock = { Self.now }
        m.enableLicensing(service: service, vault: vault)
        return m
    }

    @Test func sourceBuildsHaveEverything() {
        let m = AppModel.preview
        #expect(m.license == .notRequired && m.isPro && !m.licensingEnabled)
        #expect(m.requirePro(.blocklists) && m.proPrompt == nil && m.isRangeAvailable(.m12))
    }

    @Test func unlicensedLocksProFeaturesOnly() {
        let m = model(MemoryLicenseVault(), ScriptedLicenseService())
        #expect(m.license == .unlicensed && !m.isPro && m.licensingEnabled)
        #expect(!m.requirePro(.profiles) && m.proPrompt == .profiles)
        #expect(m.isRangeAvailable(.h24) && m.isRangeAvailable(.m5) && !m.isRangeAvailable(.d7) && !m.isRangeAvailable(.m12))
    }

    @Test func storedLicenseUnlocksAtOnceWithoutNetwork() {
        let service = ScriptedLicenseService()
        let m = model(MemoryLicenseVault(Self.record()), service)
        #expect(m.isPro && m.license.record?.activationID == "act-1" && service.calls.isEmpty)
    }

    @Test func longRangesFallBackWithoutPro() {
        let m = AppModel.preview
        m.monitorRange = .d30
        m.enableLicensing(service: ScriptedLicenseService(), vault: MemoryLicenseVault())
        #expect(m.monitorRange == .h24)
    }

    @Test func activationStoresTheLicense() async throws {
        let vault = MemoryLicenseVault(), service = ScriptedLicenseService()
        let m = model(vault, service)
        m.proPrompt = .blocklists
        service.onActivate(.success(Self.record()))
        try await m.activateLicense(key: "  EGRON-KEY\n")
        #expect(service.calls == ["activate EGRON-KEY"])
        #expect(m.isPro && vault.load()?.activationID == "act-1" && m.proPrompt == nil && !m.licenseBusy)
    }

    @Test func failedActivationChangesNothing() async {
        let vault = MemoryLicenseVault(), service = ScriptedLicenseService()
        let m = model(vault, service)
        service.onActivate(.failure(.notPermitted("Activation limit reached")))
        await #expect(throws: LicenseError.notPermitted("Activation limit reached")) { try await m.activateLicense(key: "EGRON-KEY") }
        #expect(!m.isPro && vault.load() == nil && !m.licenseBusy)
    }

    @Test func recheckOnlyWhenDue() async {
        let service = ScriptedLicenseService()
        let m = model(MemoryLicenseVault(Self.record(validated: Self.now.addingTimeInterval(-86_400))), service)
        await m.revalidateLicenseIfDue()
        #expect(service.calls.isEmpty)
        let old = model(MemoryLicenseVault(Self.record(validated: Self.now.addingTimeInterval(-8 * 86_400))), service)
        await old.revalidateLicenseIfDue()
        #expect(service.calls == ["validate"] && old.license.record?.lastValidatedAt == Self.now)
    }

    @Test func offlineKeepsTheLicense() async {
        let vault = MemoryLicenseVault(Self.record(validated: Self.now.addingTimeInterval(-400 * 86_400)))
        let service = ScriptedLicenseService()
        service.onValidate(.failure(.unreachable("offline")))
        let m = model(vault, service)
        await m.revalidateLicenseIfDue()
        service.onValidate(.failure(.server(503)))
        await m.revalidateLicenseIfDue()
        #expect(m.isPro && vault.load() != nil && m.lastError == nil)
    }

    @Test func revokedLicenseIsRemovedAndExplained() async {
        let vault = MemoryLicenseVault(Self.record(validated: Self.now.addingTimeInterval(-30 * 86_400)))
        let service = ScriptedLicenseService()
        service.onValidate(.failure(.invalidKey))
        let m = model(vault, service)
        let profileCount = m.profiles.count
        await m.revalidateLicenseIfDue()
        #expect(!m.isPro && vault.load() == nil && m.lastError?.title == "Egron Pro license removed")
        #expect(m.profiles.count == profileCount)   // nothing that exists is touched
    }

    @Test func deactivationFreesTheSlot() async throws {
        let vault = MemoryLicenseVault(Self.record()), service = ScriptedLicenseService()
        let m = model(vault, service)
        try await m.deactivateLicense()
        #expect(service.calls == ["deactivate"] && !m.isPro && vault.load() == nil)
    }

    @Test func deactivationOfflineKeepsTheLicenseUntilRemovedLocally() async throws {
        let vault = MemoryLicenseVault(Self.record()), service = ScriptedLicenseService()
        service.onDeactivate(.failure(.unreachable("offline")))
        let m = model(vault, service)
        await #expect(throws: LicenseError.unreachable("offline")) { try await m.deactivateLicense() }
        #expect(m.isPro && vault.load() != nil)
        try m.removeLicenseFromThisMac()
        #expect(!m.isPro && vault.load() == nil)
    }
}
