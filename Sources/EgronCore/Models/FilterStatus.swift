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
    /// True when the green live dot may pulse.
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
