import Foundation

/// What the traffic filter is really doing. The UI must show this verbatim and never claim more.
public enum FilterStatus: Sendable, Codable, Hashable {
    case active
    case off
    /// Connections are observed and logged but not blocked (no network extension).
    case monitoringOnly
    /// The backend cannot run (no backend injected, extension missing, not approved, crashed...).
    case unavailable(reason: String)

    public var isFiltering: Bool { self == .active }
    /// True when Egron is filtering or monitoring connections.
    public var isLive: Bool {
        switch self { case .active, .monitoringOnly: true; case .off, .unavailable: false }
    }

    public var text: String {
        switch self {
        case .active: "Filter active"
        case .off: "Filter off: not protecting"
        case .monitoringOnly: "Monitoring only: not filtering"
        case .unavailable(let reason): "Filter unavailable: \(reason)"
        }
    }
    public var shortText: String {
        switch self { case .active: "Active"; case .off: "Off"; case .monitoringOnly: "Monitoring"; case .unavailable: "Unavailable" }
    }
}

/// Something only the user can fix before the filter extension can filter. Reported by backends that install the
/// extension; `nil` on `FilterBackend.setupIssues` means none is known any more (the filter became active).
public enum FilterSetupIssue: String, Sendable, Codable, Hashable {
    /// macOS blocked the extension until it is allowed in System Settings.
    case needsApproval
    /// The content filter was refused at its prompt, or turned off in System Settings.
    case filterNotAllowed
    /// macOS loads the extension only from an app in /Applications.
    case notInApplications

    public var text: String {
        switch self {
        case .needsApproval: "Waiting for Egron to be allowed in System Settings"
        case .filterNotAllowed: "The content filter was not allowed"
        case .notInApplications: "Egron has to run from the Applications folder"
        }
    }
}
