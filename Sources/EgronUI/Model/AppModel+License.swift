import Foundation
import SystemConfiguration
import EgronCore

/// Whether this copy needs an Egron Pro license for the Pro features, and whether it has one.
public enum LicenseState: Hashable, Sendable {
    /// Licensing is off (a copy built from source, tests, previews): every feature is unlocked.
    case notRequired
    /// Official build without a license: the free features only.
    case unlicensed
    /// Official build with an activated license.
    case licensed(LicenseRecord)

    public var record: LicenseRecord? { if case .licensed(let r) = self { r } else { nil } }
}

/// What Egron Pro adds. Protection itself (monitoring, alerts, rules, blocking) is free; Pro adds the features for
/// organising and automating it. Losing a license never changes what is enforced: profiles, blocklists and groups
/// that exist keep working, only creating and importing new ones is locked.
public enum ProFeature: String, Identifiable, Hashable, Sendable, CaseIterable {
    case profiles, networkSwitching, blocklists, longHistory, trafficExport, ruleGroups, appGroups, tidyUp, rulesTransfer

    public var id: String { rawValue }

    /// "More Profiles"
    public var title: String {
        switch self {
        case .profiles: "More Profiles"
        case .networkSwitching: "Switching by Network"
        case .blocklists: "Blocklists"
        case .longHistory: "Long Traffic History"
        case .trafficExport: "Traffic Export"
        case .ruleGroups: "More Rule Groups"
        case .appGroups: "Application Groups"
        case .tidyUp: "Tidy Up"
        case .rulesTransfer: "Rules Import and Export"
        }
    }

    /// One sentence for the Egron Pro sheet.
    public var summary: String {
        switch self {
        case .profiles: "Keep separate sets of rules and blocklists, like Home, Work and Travel."
        case .networkSwitching: "Switch profiles automatically when you join a Wi-Fi network or plug in Ethernet."
        case .blocklists: "Import lists of ad, tracker and malware domains, with exceptions for what you need."
        case .longHistory: "See traffic for the last 7 days, 30 days and 12 months. Egron already records it, so it appears as soon as you upgrade."
        case .trafficExport: "Export traffic reports as CSV."
        case .ruleGroups: "Organise rules into groups you can turn on per profile."
        case .appGroups: "Write one rule for a whole set of applications."
        case .tidyUp: "Find rules that are redundant, never match, or point at apps that are gone."
        case .rulesTransfer: "Back up your rules or move them to another Mac."
        }
    }
}

extension AppModel {
    // MARK: State

    /// True when the Pro features are available: licensing is off, or a license is active.
    public var isPro: Bool {
        switch license {
        case .notRequired, .licensed: true
        case .unlicensed: false
        }
    }

    /// True when this copy sells Egron Pro (official build), whether or not it is licensed.
    public var licensingEnabled: Bool { license != .notRequired }

    /// Returns true when `feature` may be used; otherwise presents the Egron Pro sheet for it and returns false.
    @discardableResult
    public func requirePro(_ feature: ProFeature) -> Bool {
        if isPro { return true }
        proPrompt = feature
        return false
    }

    /// Whether a traffic range is available: the last 24 hours are free, longer ranges are Pro.
    public func isRangeAvailable(_ range: TrafficRange) -> Bool {
        isPro || range.duration <= TrafficRange.h24.duration
    }

    // MARK: Setup

    /// Turns licensing on (official builds). Reads the stored license at once, so the first frame is right.
    public func enableLicensing(service: any LicenseService, vault: any LicenseVault) {
        licenseService = service
        licenseVault = vault
        license = vault.load().map(LicenseState.licensed) ?? .unlicensed
        clampLockedRanges()
    }

    /// Re-checks the license in the background: soon after launch, then every few hours while Egron runs.
    func startLicenseChecks() {
        guard licenseService != nil else { return }
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                await self?.revalidateLicenseIfDue()
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        })
    }

    // MARK: Actions

    /// Activates `key` on this Mac and stores it in the keychain.
    public func activateLicense(key rawKey: String) async throws {
        guard let service = licenseService, let vault = licenseVault else { return }
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw LicenseError.invalidKey }
        licenseBusy = true
        defer { licenseBusy = false }
        let record = try await service.activate(key: key, deviceLabel: Self.deviceName(), now: clock())
        try vault.save(record)
        license = .licensed(record)
        proPrompt = nil
    }

    /// Frees this Mac's device slot on Polar and removes the license here. Throws (and keeps the license) when
    /// Polar can't be reached; `removeLicenseFromThisMac()` removes it locally anyway.
    public func deactivateLicense() async throws {
        guard let service = licenseService, let record = license.record else { return }
        licenseBusy = true
        defer { licenseBusy = false }
        try await service.deactivate(record)
        try removeLicenseFromThisMac()
    }

    /// Removes the license from this Mac only. Its device slot stays in use until it is freed in Polar's
    /// customer portal.
    public func removeLicenseFromThisMac() throws {
        guard licenseService != nil else { return }
        try licenseVault?.remove()
        license = .unlicensed
        clampLockedRanges()
    }

    /// Asks Polar to confirm the license when the last confirmation is older than `interval`. Only a definite
    /// "not valid" answer removes the license; no network, Polar outages and rate limits change nothing.
    public func revalidateLicenseIfDue(interval: TimeInterval = 7 * 86_400) async {
        guard let service = licenseService, let vault = licenseVault, let record = license.record, !licenseBusy else { return }
        let now = clock()
        guard now.timeIntervalSince(record.lastValidatedAt) >= interval else { return }
        do {
            let updated = try await service.validate(record, now: now)
            guard license.record?.activationID == record.activationID else { return }   // changed meanwhile
            try? vault.save(updated)
            license = .licensed(updated)
        } catch .invalidKey {
            guard license.record?.activationID == record.activationID else { return }
            try? vault.remove()
            license = .unlicensed
            clampLockedRanges()
            lastError = ModelError(title: "Egron Pro license removed",
                                   message: "Polar reports that the license on this Mac is no longer valid (it was refunded, revoked, or this Mac was removed from it). Your profiles, blocklists and rules keep working; creating new ones needs a license.")
        } catch {
            log.info("license check deferred: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Helpers

    /// Without Pro, ranges longer than a day fall back to the last 24 hours.
    func clampLockedRanges() {
        if !isRangeAvailable(monitorRange) { monitorRange = .h24 }
    }

    /// The Mac's name as set in System Settings > General > Sharing, used to label its device slot.
    static func deviceName() -> String {
        let name = SCDynamicStoreCopyComputerName(nil, nil) as String?
        return name.flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
    }
}
