import Foundation
import SystemConfiguration
import EgronCore

/// Whether this copy needs an Egron Pro license, and whether it has one.
public enum LicenseState: Hashable, Sendable {
    case notRequired
    case unlicensed
    case licensed(LicenseRecord)

    public var record: LicenseRecord? { if case .licensed(let r) = self { r } else { nil } }
}

/// What Egron Pro adds. Protection is free; losing a license never changes what is enforced, only creating new items.
public enum ProFeature: String, Identifiable, Hashable, Sendable, CaseIterable {
    case profiles, networkSwitching, blocklists, trafficExport, appGroups, rulesTransfer, scheduledRules

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .profiles: String(localized: "More Profiles")
        case .networkSwitching: String(localized: "Switching by Network")
        case .blocklists: String(localized: "Blocklists")
        case .trafficExport: String(localized: "Traffic Export")
        case .appGroups: String(localized: "Application Groups")
        case .rulesTransfer: String(localized: "Rules Import and Export")
        case .scheduledRules: String(localized: "Scheduled Rules")
        }
    }

    public var summary: String {
        switch self {
        case .profiles: String(localized: "Keep separate sets of rules and blocklists, like Home, Work and Travel.")
        case .networkSwitching: String(localized: "Switch profiles automatically when you join a Wi-Fi network or plug in Ethernet.")
        case .blocklists: String(localized: "Subscribe to or import lists of ad, tracker and malware domains, with exceptions for what you need.")
        case .trafficExport: String(localized: "Export traffic reports as CSV.")
        case .appGroups: String(localized: "Write one rule for a whole set of applications.")
        case .rulesTransfer: String(localized: "Back up your rules or move them to another Mac.")
        case .scheduledRules: String(localized: "Make a rule apply only on the days and hours you choose, like work hours or at night.")
        }
    }
}

extension AppModel {
    // MARK: - State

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

    // MARK: - Setup

    public func enableLicensing(service: any LicenseService, vault: any LicenseVault) {
        licenseService = service
        licenseVault = vault
        license = vault.load().map(LicenseState.licensed) ?? .unlicensed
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

    // MARK: - Actions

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

    /// Throws, keeping the license, when Polar can't be reached; `removeLicenseFromThisMac()` always works locally.
    public func deactivateLicense() async throws {
        guard let service = licenseService, let record = license.record else { return }
        licenseBusy = true
        defer { licenseBusy = false }
        try await service.deactivate(record)
        try removeLicenseFromThisMac()
    }

    /// Removes the license from this Mac only; its device slot stays in use until freed in Polar's customer portal.
    public func removeLicenseFromThisMac() throws {
        guard licenseService != nil else { return }
        try licenseVault?.remove()
        license = .unlicensed
    }

    /// Only a definite "not valid" answer removes the license; network failures and rate limits change nothing.
    public func revalidateLicenseIfDue(interval: TimeInterval = 7 * 86_400) async {
        guard let service = licenseService, let vault = licenseVault, let record = license.record, !licenseBusy else { return }
        let now = clock()
        guard now.timeIntervalSince(record.lastValidatedAt) >= interval else { return }
        do {
            let updated = try await service.validate(record, now: now)
            guard license.record?.activationID == record.activationID else { return }
            try? vault.save(updated)
            license = .licensed(updated)
        } catch .invalidKey {
            guard license.record?.activationID == record.activationID else { return }
            try? vault.remove()
            license = .unlicensed
            lastError = ModelError(title: String(localized: "Egron Pro license removed"),
                                   message: String(localized: "Polar reports that the license on this Mac is no longer valid (it was refunded, revoked, or this Mac was removed from it). Your profiles, blocklists and rules keep working; creating new ones needs a license."))
        } catch {
            log.info("license check deferred: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func deviceName() -> String {
        let name = SCDynamicStoreCopyComputerName(nil, nil) as String?
        return name.flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
    }
}
