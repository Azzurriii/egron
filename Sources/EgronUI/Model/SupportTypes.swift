import Foundation
import EgronCore

public enum ConnectionGrouping: String, CaseIterable, Sendable, Hashable, Identifiable {
    case apps, domains, countries
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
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
    /// "Springfield, Illinois" or "Paris"; the country name when no city is known.
    public var placeName: String {
        guard hasCity else { return country }
        if let region, region != city { return "\(city), \(region)" }
        return city
    }
}

public enum BlocklistCheck: Hashable, Sendable {
    case empty
    case blocked(listName: String, entry: String)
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

/// What the rule editor window edits. Present with `AppModel.presentRuleEditor...`, commit with `commitRuleEditor`.
public struct RuleEditorRequest: Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var rule: Rule
    public var isNew: Bool
    public var context: String?
    /// Committing answers it and its folded duplicates with the rule's action; cancelling leaves it pending.
    public var alert: PendingAlert?
    public var title: String { isNew ? "New Rule" : "Edit Rule" }
}

public enum MonitorDecision: String, CaseIterable, Sendable, Hashable, Identifiable {
    case all, allowed, denied
    public var id: String { rawValue }
    public var title: String { switch self { case .all: "All Rules"; case .allowed: "Allowed"; case .denied: "Denied" } }
}

public nonisolated struct MonitorFilter: Equatable, Sendable {
    public enum Direction: String, CaseIterable, Sendable, Hashable, Identifiable {
        case all, outgoing, incoming
        public var id: String { rawValue }
        public var title: String { switch self { case .all: "Both Directions"; case .outgoing: "Outgoing"; case .incoming: "Incoming" } }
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
            var text = DisplayCount.servers(count)
            if cities.count > 1 { text += String(localized: ", \(cities.count) cities") }
            return text
        }
        guard let first else { return String(localized: "Unknown") }
        if !countries.isEmpty { return String(localized: "\(countries.count + 1) countries") }
        if first.isLocal { return String(localized: "Local network") }
        return sameCity && first.hasCity ? first.shortName : first.localizedCountry
    }

    static func text(for connections: [Connection], groupedByCountry: Bool) -> String {
        var location = GroupLocation(groupedByCountry: groupedByCountry)
        for connection in connections { location.include(connection.endpoint.geo) }
        return location.text
    }
}

// Use the app's chosen language, including a per-app override in System Settings.
nonisolated let displayLocale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")

extension GeoLocation {
    nonisolated var localizedCountry: String {
        if isLocal { return String(localized: "Local network") }
        return displayLocale.localizedString(forRegionCode: countryCode) ?? country
    }

    nonisolated var localizedPlaceName: String {
        if isLocal { return localizedCountry }
        return [city, region ?? "", localizedCountry].filter { !$0.isEmpty }.reduce(into: [String]()) { out, part in
            if out.last != part { out.append(part) }
        }.joined(separator: ", ")
    }

    nonisolated var localizedLongName: String {
        isLocal || city.isEmpty ? localizedCountry : "\(city), \(localizedCountry)"
    }
}

extension Endpoint {
    nonisolated var localizedNetworkLabel: String {
        network?.label ?? (geo?.isLocal == true ? String(localized: "Local network") : String(localized: "Unknown"))
    }
}

extension NetworkInterface {
    nonisolated var localizedName: String {
        switch kind {
        case .ethernet: String(localized: "Ethernet (\(name))")
        case .loopback: String(localized: "Loopback (\(name))")
        default: displayName
        }
    }
}

extension FilterStatus {
    nonisolated var localizedText: String {
        if case .unavailable(let reason) = self {
            let detail = NSLocalizedString(reason, comment: "Why the filter is unavailable")
            return String(localized: "Filter unavailable: \(detail)")
        }
        return NSLocalizedString(text, comment: "Filter status")
    }
}

// These counts also appear in summaries with several independently pluralized nouns.
nonisolated enum DisplayCount {
    static func apps(_ n: Int) -> String {
        n == 1 ? String(localized: "1 app") : String(localized: "\(n) apps")
    }

    static func applications(_ n: Int) -> String {
        n == 1 ? String(localized: "1 application") : String(localized: "\(n) applications")
    }

    static func connections(_ n: Int) -> String {
        n == 1 ? String(localized: "1 connection") : String(localized: "\(n) connections")
    }

    static func rules(_ n: Int) -> String {
        n == 1 ? String(localized: "1 rule") : String(localized: "\(n) rules")
    }

    static func groups(_ n: Int) -> String {
        n == 1 ? String(localized: "1 group") : String(localized: "\(n) groups")
    }

    static func cities(_ n: Int) -> String {
        n == 1 ? String(localized: "1 city") : String(localized: "\(n) cities")
    }

    static func servers(_ n: Int) -> String {
        n == 1 ? String(localized: "1 server") : String(localized: "\(n) servers")
    }

    static func trackers(_ trackers: Int, companies: Int) -> String {
        let count = trackers == 1 ? String(localized: "1 tracker") : String(localized: "\(trackers) trackers")
        let sources = companies == 1 ? String(localized: "1 company") : String(localized: "\(companies) companies")
        return String(localized: "\(count) from \(sources)")
    }
}
