import Foundation
import EgronCore

public enum ConnectionGrouping: String, CaseIterable, Sendable, Hashable, Identifiable {
    case apps, domains, countries
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .apps: String(localized: "Apps")
        case .domains: String(localized: "Domains")
        case .countries: String(localized: "Countries")
        }
    }
}

public struct ConnectionGroup: Identifiable, Hashable, Sendable {
    public var id: String
    public var grouping: ConnectionGrouping
    public var title: String
    public var app: AppIdentity?
    public var countryCode: String?
    public var connections: [Connection]
    public var bytesSent: UInt64
    public var bytesReceived: UInt64
    public var totalConnections: Int
    public var lastSeen: Date
    public var isLive: Bool
    public var verdict: RuleBadge.Kind
    public var locationSummary: String
}

public struct MatchedRuleInfo: Hashable, Sendable {
    public var title: String
    public var meta: String
    public var ruleID: UUID?
    public var blocklistID: UUID?
    public var action: RuleAction
}

/// One process a rule decided connections for, from the recorded connections.
public struct RuleProcessMatch: Identifiable, Hashable, Sendable {
    public var id: String { app.id }
    public var app: AppIdentity
    public var connections: Int
    public var lastSeen: Date
}

public struct ApplicationSummary: Identifiable, Hashable, Sendable {
    public var id: String { app.id }
    public var app: AppIdentity
    /// Rules that name this app or an application group containing it. Rules for every app are not counted.
    public var ruleCount: Int
    public var flowCount: Int
    public var totalConnections: Int
    public var allowedCount: Int
    public var deniedCount: Int
    public var bytesSent: UInt64
    public var bytesReceived: UInt64
    public var lastSeen: Date?
    public var isLive: Bool
    public var verdict: RuleBadge.Kind
}

/// One place on the map: a city, or a whole country when the GeoIP database only knows countries. `id` is `GeoLocation.id`.
public struct MapPin: Identifiable, Hashable, Sendable {
    public var id: String
    public var city: String
    public var region: String? = nil
    public var country: String
    public var countryCode: String
    public var latitude: Double
    public var longitude: Double
    public var connections: Int
    public var denied: Int
    public var allDenied: Bool { connections > 0 && denied >= connections }
    public var hasCity: Bool { !city.isEmpty }
    var localizedCountry: String { CountryNames.byCode[countryCode] ?? country }
    /// "Springfield, Illinois" or "Paris"; the country name when no city is known.
    public var placeName: String {
        guard hasCity else { return localizedCountry }
        if let region, region != city { return "\(city), \(region)" }
        return city
    }
}

public enum BlocklistCheck: Hashable, Sendable {
    case empty
    case blocked(listName: String, entry: String)
    case reported(UUID, String)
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

    var localizedText: String {
        var lines = [String(localized: "\(addedRules) rules added.")]
        if addedGroups > 0 { lines.append(String(localized: "\(addedGroups) groups added.")) }
        if skippedRules > 0 { lines.append(String(localized: "\(skippedRules) rules skipped because you already have them.")) }
        return lines.sentenceJoined
    }
}

public enum RulesImportMode: Sendable { case merge, replace }

/// What the rule editor window edits. Present with `AppModel.presentRuleEditor...`, commit with `commitRuleEditor`.
public struct RuleEditorRequest: Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var rule: Rule
    public var isNew: Bool
    public var context: String?
    /// Committing answers it and its folded duplicates with the rule's action; cancelling leaves it pending.
    public var alert: PendingAlert?
    public var title: String { isNew ? String(localized: "New Rule") : String(localized: "Edit Rule") }
}

public enum MonitorDecision: String, CaseIterable, Sendable, Hashable, Identifiable {
    case all, allowed, denied
    public var id: String { rawValue }
    public var title: String { 
        switch self {
        case .all: String(localized: "All Rules")
        case .allowed: String(localized: "Allowed")
        case .denied: String(localized: "Denied")
        }
    }
}

public nonisolated struct MonitorFilter: Equatable, Sendable {
    public enum Direction: String, CaseIterable, Sendable, Hashable, Identifiable {
        case all, outgoing, incoming
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .all: String(localized: "Both Directions")
            case .outgoing: TrafficDirection.outgoing.localizedTitle
            case .incoming: TrafficDirection.incoming.localizedTitle
            }
        }
    }

    public var decision: MonitorDecision = .all
    public var liveOnly = false
    public var direction: Direction = .all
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

/// Valid for one rules revision and a short time, since expiry depends on the clock.
struct AnalysisCache {
    var hasBlocklists = false
    var revision = -1
    var computedAt = Date.distantPast
    var redundantIDs: Set<UUID>?
    var nextExpiry = Date.distantFuture
    var suggestions: [RuleSuggestion]?
    var byRule: [UUID: RuleSuggestionKind] = [:]
    var explanations: [UUID: String] = [:]
}

struct TrafficCache {
    struct Key: Hashable { var range: TrafficRange; var appID: String? }
    var version = -1
    var reports: [Key: TrafficReport] = [:]
    var appChoices: [TrafficRange: [AppIdentity]] = [:]
}

/// The location column of a group of connections: one city when they all share it, else the country, else a count.
nonisolated struct GroupLocation {
    /// What `GeoLocation.id` tells apart, without building that string for every connection.
    private struct CityKey: Hashable {
        var countryCode: String, region: String?, city: String
        init(_ geo: GeoLocation) { countryCode = geo.countryCode; region = geo.region; city = geo.city }
    }

    let groupedByCountry: Bool
    private var first: GeoLocation?
    private var sameCity = true
    private var countries = Set<String>()
    private var cities = Set<CityKey>()
    private var count = 0

    init(groupedByCountry: Bool) { self.groupedByCountry = groupedByCountry }

    mutating func include(_ geo: GeoLocation?) {
        count += 1
        guard let geo else { sameCity = false; return }
        if groupedByCountry {
            if geo.hasCity { cities.insert(CityKey(geo)) }
        } else if let first {
            if geo.countryCode != first.countryCode { countries.insert(geo.countryCode) }
            if sameCity && CityKey(geo) != CityKey(first) { sameCity = false }
        } else {
            first = geo
        }
    }

    var text: String {
        if groupedByCountry {
            var parts = [String(localized: "\(count) servers")]
            if cities.count > 1 { parts.append(String(localized: "\(cities.count) cities")) }
            return parts.commaJoined
        }
        guard let first else { return CommonText.unknown }
        if !countries.isEmpty { return String(localized: "\(countries.count + 1) countries") }
        return sameCity ? first.localizedShortName : first.localizedCountry
    }

    static func text(for connections: [Connection], groupedByCountry: Bool) -> String {
        var location = GroupLocation(groupedByCountry: groupedByCountry)
        for connection in connections { location.include(connection.endpoint.geo) }
        return location.text
    }
}
