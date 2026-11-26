import Foundation
import EgronCore

/// How the Network Monitor groups connections.
public enum ConnectionGrouping: String, CaseIterable, Sendable, Hashable, Identifiable {
    case apps, domains, countries
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

/// A group of flows (one app, one domain or one country) with totals, as shown by an expandable row.
public struct ConnectionGroup: Identifiable, Hashable, Sendable {
    public var id: String
    public var grouping: ConnectionGrouping
    /// "Slack", "slack.com", "United States".
    public var title: String
    /// Set when grouped by app.
    public var app: AppIdentity?
    /// Set when grouped by country.
    public var countryCode: String?
    public var connections: [Connection]
    public var bytesSent: UInt64
    public var bytesReceived: UInt64
    /// Sum of `connectionCount` over the flows.
    public var totalConnections: Int
    public var lastSeen: Date
    public var isLive: Bool
    public var verdict: RuleBadge.Kind
    /// "United States", "4 countries", "Local network".
    public var locationSummary: String
}

/// The rule (or blocklist, or default) that decided a connection, with the text the inspector shows.
public struct MatchedRuleInfo: Hashable, Sendable {
    public var title: String
    /// "My Rules, 1,204 matches, since 12 Oct"
    public var meta: String
    public var ruleID: UUID?
    public var blocklistID: UUID?
    public var action: RuleAction
}

/// One row of the Applications screen.
public struct ApplicationSummary: Identifiable, Hashable, Sendable {
    public var id: String { app.id }
    public var app: AppIdentity
    /// Rules that name this app or an application group containing it (rules for every app are not counted).
    public var ruleCount: Int
    public var flowCount: Int
    public var totalConnections: Int
    /// Connection attempts that were allowed / denied.
    public var allowedCount: Int
    public var deniedCount: Int
    public var bytesSent: UInt64
    public var bytesReceived: UInt64
    public var lastSeen: Date?
    public var isLive: Bool
    public var verdict: RuleBadge.Kind
}

/// A city on the map.
public struct MapPin: Identifiable, Hashable, Sendable {
    public var id: String
    public var city: String
    public var country: String
    public var countryCode: String
    public var latitude: Double
    public var longitude: Double
    public var connections: Int
    public var denied: Int
    /// True when every connection to this city was denied (drawn red).
    public var allDenied: Bool { connections > 0 && denied >= connections }
}

/// Result of "Check a domain or IP address" on the Blocklists screen.
public enum BlocklistCheck: Hashable, Sendable {
    case empty
    case blocked(listName: String, entry: String)
    /// Present on a list that is turned off.
    case onDisabledList(listName: String)
    case clear
}

public struct ModelError: Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var title: String
    public var message: String
}

public struct RulesImportSummary: Hashable, Sendable {
    public var addedRules: Int
    public var skippedRules: Int
    public var addedGroups: Int
}

public enum RulesImportMode: Sendable { case merge, replace }

/// What the rule editor sheet edits. Present with `AppModel.presentRuleEditor...`; commit with `commitRuleEditor`.
public struct RuleEditorRequest: Identifiable, Hashable, Sendable {
    public var id = UUID()
    /// The draft. For a new rule it is not yet stored.
    public var rule: Rule
    public var isNew: Bool
    /// Context line, e.g. "From connection to wss-primary.slack.com".
    public var context: String?
    /// The pending alert this editor was opened from ("More Options…"). Committing the rule answers it (and the
    /// duplicates folded into it) with the rule's action; cancelling leaves it pending.
    public var alert: PendingAlert?
    public var title: String { isNew ? "New Rule" : "Edit Rule" }
}

/// How the Network Monitor's Rule filter treats connections.
public enum MonitorDecision: String, CaseIterable, Sendable, Hashable, Identifiable {
    case all, allowed, denied
    public var id: String { rawValue }
    public var title: String { switch self { case .all: "All Rules"; case .allowed: "Allowed"; case .denied: "Denied" } }
}

/// The Network Monitor's filter set. Lives in `AppModel.monitorFilter`.
public struct MonitorFilter: Equatable, Sendable {
    public enum Direction: String, CaseIterable, Sendable, Hashable, Identifiable {
        case all, outgoing, incoming
        public var id: String { rawValue }
        public var title: String { switch self { case .all: "Both Directions"; case .outgoing: "Outgoing"; case .incoming: "Incoming" } }
    }

    public var decision: MonitorDecision = .all
    public var liveOnly = false
    public var direction: Direction = .all
    /// Empty means every protocol.
    public var transports: Set<TransportProtocol> = []

    public init() {}

    public var isActive: Bool { self != MonitorFilter() }

    public func accepts(_ c: Connection) -> Bool {
        switch decision {
        case .all: break
        case .allowed: if c.isDenied { return false }
        case .denied: if !c.isDenied { return false }
        }
        if liveOnly && !c.isLive { return false }
        switch direction {
        case .all: break
        case .outgoing: if c.direction != .outgoing { return false }
        case .incoming: if c.direction != .incoming { return false }
        }
        if !transports.isEmpty && !transports.contains(c.endpoint.transport) { return false }
        return true
    }
}

// MARK: - Caches

/// Tidy Up suggestions and rule explanations, valid for one rules revision (and a short time, because "unused for
/// 90 days" and rule expiry depend on the clock).
struct AnalysisCache {
    var revision = -1
    var computedAt = Date.distantPast
    var suggestions: [RuleSuggestion]?
    var byRule: [UUID: RuleSuggestionKind] = [:]
    var explanations: [UUID: String] = [:]
}

/// Traffic reports by (range, application), valid for one data version.
struct TrafficCache {
    struct Key: Hashable { var range: TrafficRange; var appID: String? }
    var version = -1
    var reports: [Key: TrafficReport] = [:]
    var appChoices: [TrafficRange: [AppIdentity]] = [:]
}
