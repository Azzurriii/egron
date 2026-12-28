import Foundation
import ServiceManagement
import AppKit
import Security

public enum LoginItemStatus: Sendable, Hashable {
    case enabled, disabled
    /// Registered, but the user still has to allow it in System Settings > General > Login Items.
    case requiresApproval

    public var isOn: Bool { self != .disabled }
}

/// The system's login-item registration. `AppModel` is the only caller; tests substitute a fake.
protocol LoginItemControlling {
    var status: LoginItemStatus { get }
    func setEnabled(_ enabled: Bool) throws
    func openSystemSettings()
}

struct SystemLoginItem: LoginItemControlling {
    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        default: .disabled
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// Where the running app is, and moving it to /Applications, where macOS loads the filter extension from.
/// `AppModel` is the only caller; tests substitute a fake.
protocol AppLocating: Sendable {
    /// Running from an app bundle signed by a developer team, outside /Applications.
    var needsMove: Bool { get }
    /// An Egron already in /Applications. It is opened instead, never replaced.
    var installedCopy: URL? { get }
    /// Puts this app into /Applications (or finds the copy there) and returns its location, once its code signature
    /// is checked against this app's own. Slow: call off the main thread.
    nonisolated func moveToApplications() throws -> URL
    /// Opens the app at `url` as a new instance and quits this one.
    func relaunch(at url: URL) async throws
}

struct SystemAppLocation: AppLocating {
    nonisolated static let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)

    private var bundleURL: URL { Bundle.main.bundleURL }
    private var destination: URL { Self.applications.appendingPathComponent(bundleURL.lastPathComponent, isDirectory: true) }

    var needsMove: Bool {
        bundleURL.pathExtension == "app" && Self.signingTeam() != nil
            && bundleURL.deletingLastPathComponent().standardizedFileURL.path != Self.applications.path
    }

    var installedCopy: URL? { FileManager.default.fileExists(atPath: destination.path) ? destination : nil }

    nonisolated func moveToApplications() throws -> URL {
        let source = Bundle.main.bundleURL
        let target = Self.applications.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        let files = FileManager.default
        // Read before the move: afterwards the running app's files are no longer where it was started from.
        let requirement = try Self.ownRequirement()
        if !files.fileExists(atPath: target.path) {
            // A disk image and an app macOS runs from a translocated, read-only copy can only be copied.
            let translocated = source.path.contains("/AppTranslocation/")
            if !translocated && files.isWritableFile(atPath: source.deletingLastPathComponent().path) {
                try files.moveItem(at: source, to: target)
            } else {
                try files.copyItem(at: source, to: target)
                do {
                    try Self.checkSignature(of: target, against: requirement)
                } catch {
                    try? files.removeItem(at: target)
                    throw error
                }
                // Gatekeeper checked this exact code when it opened it, and the copy satisfies the same signature
                // requirement. Left quarantined, macOS would run the copy translocated again, outside /Applications.
                if translocated { Self.removeQuarantine(under: target) }
                return target
            }
        }
        try Self.checkSignature(of: target, against: requirement)
        return target
    }

    func relaunch(at url: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        NSApp.terminateFromTask()
    }

    /// The developer team the running app is signed by; `nil` for ad-hoc and unsigned builds.
    nonisolated static func signingTeam() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// The running app's designated requirement: its identifier and developer team.
    nonisolated static func ownRequirement() throws -> SecRequirement {
        var code: SecCode?
        var running: SecStaticCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &running) == errSecSuccess, let running,
              SecCodeCopyDesignatedRequirement(running, [], &requirement) == errSecSuccess, let requirement
        else { throw AppLocationError.signatureMismatch(Bundle.main.bundleURL) }
        return requirement
    }

    /// Throws unless every file of the app at `url` is intact and it satisfies `requirement`.
    nonisolated static func checkSignature(of url: URL, against requirement: SecRequirement) throws {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode
        else { throw AppLocationError.signatureMismatch(url) }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess else {
            throw AppLocationError.signatureMismatch(url)
        }
    }

    private nonisolated static func removeQuarantine(under root: URL) {
        var items: [URL] = [root]
        if let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in walker { items.append(url) }
        }
        for var url in items {
            var values = URLResourceValues()
            values.quarantineProperties = nil
            try? url.setResourceValues(values)
        }
    }
}

enum AppLocationError: LocalizedError {
    case signatureMismatch(URL)

    var errorDescription: String? {
        switch self {
        case .signatureMismatch(let url): String(localized: "The app at \(url.path) is not signed like this copy of Egron.")
        }
    }
}
