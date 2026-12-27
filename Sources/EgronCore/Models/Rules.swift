import Foundation

public enum RuleAction: String, Sendable, Codable, CaseIterable, Hashable, Identifiable {
    case allow, deny, ask
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    /// Deny 2, ask 1, allow 0: how much an action holds a connection back.
    public var strictness: Int {
        switch self { case .allow: 0; case .ask: 1; case .deny: 2 }
    }
}

// MARK: - Matchers

public enum AppMatcher: Sendable, Hashable, Codable {
    case any
    case app(AppRef)
    case group(UUID)
    /// macOS background services (`AppleServices.matches`).
    case appleServices

    enum CodingKeys: String, CodingKey { case kind, app, group }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "any": self = .any
        case "app": self = .app(try c.decode(AppRef.self, forKey: .app))
        case "group": self = .group(try c.decode(UUID.self, forKey: .group))
        case "appleServices": self = .appleServices
        case let other: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown app matcher \(other)")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .any: try c.encode("any", forKey: .kind)
        case .app(let a): try c.encode("app", forKey: .kind); try c.encode(a, forKey: .app)
        case .group(let g): try c.encode("group", forKey: .kind); try c.encode(g, forKey: .group)
        case .appleServices: try c.encode("appleServices", forKey: .kind)
        }
    }
}

public enum ServerMatcher: Sendable, Hashable, Codable {
    case any
    case host(String)
    case domain(String)
    /// A single address (/32, /128) or a range.
    case cidr(CIDR)
    /// Any server whose address is in one of these countries (ISO 3166 alpha-2 codes in capitals, never empty).
    case country(Set<String>)
    /// Any server in `AppleServices.domains`. Ranks like `any` (it narrows a rule without making it beat more rules).
    case appleDomains

    /// `appleDomains` is stored as `any` with `only`, so a build that predates it, such as a filter extension not yet
    /// replaced after an update, reads the broader rule it replaced instead of rejecting the whole configuration.
    /// `country` has its own kind instead: read as `any`, a rule denying one country would block every server.
    enum CodingKeys: String, CodingKey { case kind, value, only, countries }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        if kind == "any" {
            switch try c.decodeIfPresent(String.self, forKey: .only) {
            case nil: self = .any
            case "appleDomains": self = .appleDomains
            case let other?: throw DecodingError.dataCorruptedError(forKey: .only, in: c, debugDescription: "Unknown server set \(other)")
            }
            return
        }
        if kind == "country" {
            let codes = try c.decode([String].self, forKey: .countries)
            let valid = codes.compactMap(CountryCode.normalize)
            guard !codes.isEmpty, valid.count == codes.count else {
                throw DecodingError.dataCorruptedError(forKey: .countries, in: c, debugDescription: "Invalid country codes")
            }
            self = .country(Set(valid))
            return
        }
        let value = try c.decode(String.self, forKey: .value)
        switch kind {
        case "host": self = .host(DomainName.normalize(value))
        case "domain": self = .domain(DomainName.normalize(value))
        case "cidr":
            guard let cidr = CIDR(value) else {
                throw DecodingError.dataCorruptedError(forKey: .value, in: c, debugDescription: "Invalid CIDR \(value)")
            }
            self = .cidr(cidr)
        default: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown server matcher \(kind)")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .any: try c.encode("any", forKey: .kind)
        case .host(let h): try c.encode("host", forKey: .kind); try c.encode(h, forKey: .value)
        case .domain(let d): try c.encode("domain", forKey: .kind); try c.encode(d, forKey: .value)
        case .cidr(let r): try c.encode("cidr", forKey: .kind); try c.encode(r.description, forKey: .value)
        case .country(let codes): try c.encode("country", forKey: .kind); try c.encode(codes.sorted(), forKey: .countries)
        case .appleDomains: try c.encode("any", forKey: .kind); try c.encode("appleDomains", forKey: .only)
        }
    }

    /// "any server", "wss-primary.slack.com", "any server in slack.com", "10.0.0.0/8", "any server in France or Spain",
    /// "Apple domains"
    public var phrase: String {
        switch self {
        case .any: "any server"
        case .host(let h): h
        case .domain(let d): "any server in \(d)"
        case .cidr(let r): r.description
        case .country(let codes):
            codes.count > 3 ? "any server in \(codes.count) countries"
                : "any server in " + CountryCode.names(codes).formatted(.list(type: .or).locale(Locale(identifier: "en_US")))
        case .appleDomains: "Apple domains"
        }
    }
    public var kindTitle: String {
        switch self {
        case .any: "Any"
        case .appleDomains: "Apple"
        case .host: "Host"
        case .domain: "Domain"
        case .cidr(let r): r.isSingleAddress ? "IP" : "IP range"
        case .country: "Country"
        }
    }
}

public enum PortMatcher: Sendable, Hashable, Codable {
    case any
    case single(UInt16)
    case range(UInt16, UInt16)

    public func matches(_ port: UInt16) -> Bool {
        switch self {
        case .any: true
        case .single(let p): p == port
        case .range(let lo, let hi): (min(lo, hi)...max(lo, hi)).contains(port)
        }
    }
    public var title: String {
        switch self { case .any: "Any"; case .single(let p): "\(p)"; case .range(let a, let b): "\(a)-\(b)" }
    }

    func covers(_ other: PortMatcher) -> Bool {
        switch (self, other) {
        case (.any, _): true
        case (.single(let a), .single(let b)): a == b
        case (.range(let lo, let hi), .single(let p)): (min(lo, hi)...max(lo, hi)).contains(p)
        case (.range(let lo, let hi), .range(let a, let b)): min(lo, hi) <= min(a, b) && max(lo, hi) >= max(a, b)
        default: false
        }
    }
}

public enum TransportMatcher: String, Sendable, Hashable, Codable, CaseIterable {
    case any, tcp, udp, icmp
    public var title: String { self == .any ? "Any" : rawValue.uppercased() }
    public func matches(_ t: TransportProtocol) -> Bool { self == .any || t.wireProtocol.rawValue == rawValue }
}

public enum DirectionMatcher: String, Sendable, Hashable, Codable, CaseIterable {
    case outgoing, incoming, both
    public var title: String { self == .both ? "Both" : rawValue.capitalized }
    public func matches(_ d: TrafficDirection) -> Bool { self == .both || d.rawValue == rawValue }
}

public enum InterfaceMatcher: Sendable, Hashable, Codable {
    case any
    case kind(NetworkInterface.Kind)
    case named(String)

    public func matches(_ i: NetworkInterface) -> Bool {
        switch self { case .any: true; case .kind(let k): i.kind == k; case .named(let n): i.name == n }
    }
    public var title: String {
        switch self { case .any: "Any interface"; case .kind(let k): k.rawValue.capitalized; case .named(let n): n }
    }

    enum CodingKeys: String, CodingKey { case kind, value }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "any": self = .any
        case "kind":
            let raw = try c.decode(String.self, forKey: .value)
            guard let k = NetworkInterface.Kind(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(forKey: .value, in: c, debugDescription: "Unknown interface kind")
            }
            self = .kind(k)
        case "named": self = .named(try c.decode(String.self, forKey: .value))
        case let other: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown interface matcher \(other)")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .any: try c.encode("any", forKey: .kind)
        case .kind(let k): try c.encode("kind", forKey: .kind); try c.encode(k.rawValue, forKey: .value)
        case .named(let n): try c.encode("named", forKey: .kind); try c.encode(n, forKey: .value)
        }
    }
}

public struct RuleCondition: Sendable, Hashable, Codable {
    public var app: AppMatcher
    public var server: ServerMatcher
    public var port: PortMatcher
    public var transport: TransportMatcher
    public var direction: DirectionMatcher
    public var interface: InterfaceMatcher

    public init(app: AppMatcher = .any, server: ServerMatcher = .any, port: PortMatcher = .any, transport: TransportMatcher = .any,
                direction: DirectionMatcher = .outgoing, interface: InterfaceMatcher = .any) {
        self.app = app; self.server = server; self.port = port; self.transport = transport
        self.direction = direction; self.interface = interface
    }
}

// MARK: - Specificity

/// How narrowly a condition targets a connection. Compared lexicographically in the order the fields are declared:
/// server first, then port, then application, then the remaining conditions. See docs/RULES.md.
public struct Specificity: Sendable, Hashable, Comparable {
    /// host / single IP = 4, domain = 3, CIDR = 2, country = 1, any or Apple domains = 0.
    public var serverRank: Int
    /// Tie-break inside a rank: more domain labels / longer prefix / fewer countries is narrower.
    public var serverDetail: Int
    /// single port = 2, range = 1, any = 0.
    public var portRank: Int
    /// specific app = 2, app group or Apple services = 1, any app = 0.
    public var appRank: Int
    public var extras: Int

    public static func < (l: Specificity, r: Specificity) -> Bool {
        (l.serverRank, l.serverDetail, l.portRank, l.appRank, l.extras) < (r.serverRank, r.serverDetail, r.portRank, r.appRank, r.extras)
    }
}

extension RuleCondition {
    public var specificity: Specificity {
        let serverRank: Int, detail: Int
        switch server {
        case .any, .appleDomains: (serverRank, detail) = (0, 0)
        case .host: (serverRank, detail) = (4, 0)
        case .cidr(let c): (serverRank, detail) = c.isSingleAddress ? (4, 0) : (2, c.prefixLength)
        case .domain(let d): (serverRank, detail) = (3, DomainName.labelCount(d))
        case .country(let codes): (serverRank, detail) = (1, -codes.count)
        }
        let portRank: Int
        switch port { case .any: portRank = 0; case .range: portRank = 1; case .single: portRank = 2 }
        let appRank: Int
        switch app { case .any: appRank = 0; case .group, .appleServices: appRank = 1; case .app: appRank = 2 }
        var extras = 0
        if transport != .any { extras += 1 }
        if direction != .both { extras += 1 }
        if interface != .any { extras += 1 }
        return Specificity(serverRank: serverRank, serverDetail: detail, portRank: portRank, appRank: appRank, extras: extras)
    }
}

// MARK: - Lifetime

public enum RuleLifetime: Sendable, Hashable, Codable {
    case forever
    case untilQuit
    /// Ends with the user's login session: at logout while Egron runs, otherwise when Egron next starts in a new session.
    case untilLogout
    case untilRestart
    case until(Date)

    /// The time limits offered when answering an alert or editing a rule.
    public static let presetDurations: [TimeInterval] = [300, 900, 1800, 3600, 86_400, 604_800]

    /// "5 Minutes", "1 Hour", "1 Day", for a preset duration.
    public static func durationTitle(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) Minutes" }
        if minutes < 1440 { let h = minutes / 60; return h == 1 ? "1 Hour" : "\(h) Hours" }
        if minutes < 10_080 { let d = minutes / 1440; return d == 1 ? "1 Day" : "\(d) Days" }
        let w = minutes / 10_080
        return w == 1 ? "1 Week" : "\(w) Weeks"
    }

    public func isExpired(at now: Date) -> Bool {
        if case .until(let d) = self { return d <= now }
        return false
    }
    public var title: String {
        switch self {
        case .forever: "Forever"
        case .untilQuit: "Until Quit"
        case .untilLogout: "Until Logout"
        case .untilRestart: "Until Restart"
        case .until(let d): "Until " + d.formatted(date: .abbreviated, time: .shortened)
        }
    }

    /// `untilLogout` is stored as `untilRestart` with `endsAtLogout`, so a build that predates it, such as a filter
    /// extension not yet replaced after an update, reads a rule that also never expires on its own instead of
    /// rejecting the whole configuration.
    enum CodingKeys: String, CodingKey { case kind, date, endsAtLogout }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "forever": self = .forever
        case "untilQuit": self = .untilQuit
        case "untilRestart": self = try c.decodeIfPresent(Bool.self, forKey: .endsAtLogout) == true ? .untilLogout : .untilRestart
        case "until": self = .until(try c.decode(Date.self, forKey: .date))
        case let other: throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown lifetime \(other)")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .forever: try c.encode("forever", forKey: .kind)
        case .untilQuit: try c.encode("untilQuit", forKey: .kind)
        case .untilLogout: try c.encode("untilRestart", forKey: .kind); try c.encode(true, forKey: .endsAtLogout)
        case .untilRestart: try c.encode("untilRestart", forKey: .kind)
        case .until(let d): try c.encode("until", forKey: .kind); try c.encode(d, forKey: .date)
        }
    }
}

// MARK: - Group & rule

public enum GroupColor: String, Sendable, Codable, CaseIterable, Hashable {
    case blue, purple, orange, gray, green, red, teal, pink, indigo, yellow
}

public struct RuleSubscription: Sendable, Codable, Hashable {
    public let url: URL
    public var updatedAt: Date
    public var checkedAt: Date
    public var lastError: String?

    public init(url: URL, at date: Date) {
        self.url = url
        updatedAt = date
        checkedAt = date
    }

    public func isDue(at now: Date) -> Bool {
        let interval = lastError == nil ? BlocklistDownload.refreshInterval : BlocklistDownload.retryInterval
        return now < checkedAt || now.timeIntervalSince(checkedAt) >= interval
    }
}

public struct RuleGroup: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var color: GroupColor
    public var isEnabled: Bool
    public var sortOrder: Int

    public var subscription: RuleSubscription?

    public var localCopy: RuleGroup {
        var copy = self
        copy.subscription = nil
        return copy
    }

    public init(id: UUID = UUID(), name: String, color: GroupColor = .blue, isEnabled: Bool = true, sortOrder: Int = 0) {
        self.id = id; self.name = name; self.color = color; self.isEnabled = isEnabled; self.sortOrder = sortOrder
    }
}

public struct Rule: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    /// User-chosen name. Empty means "use the generated title".
    public var name: String
    public var notes: String
    public var action: RuleAction
    public var condition: RuleCondition
    public var isEnabled: Bool
    public var createdAt: Date
    public var lastMatchedAt: Date?
    public var matchCount: Int
    public var lifetime: RuleLifetime
    public var groupID: UUID
    /// Position inside its group (lower first). Used for display only; precedence never depends on it.
    public var sortOrder: Int
    /// Set when this rule is an "allowed exception" to a blocklist.
    public var exceptionForBlocklistID: UUID?
    /// A priority rule beats every rule that is not one, and every blocklist entry, whatever its specificity.
    /// Between priority rules the usual precedence applies. Alerts never create them.
    public var isPriority: Bool
    /// When set, the rule applies only inside this weekly window; nil means at all times.
    public var schedule: RuleSchedule?

    public init(id: UUID = UUID(), name: String = "", notes: String = "", action: RuleAction, condition: RuleCondition,
                isEnabled: Bool = true, createdAt: Date = Date(),
                lastMatchedAt: Date? = nil, matchCount: Int = 0, lifetime: RuleLifetime = .forever, groupID: UUID,
                sortOrder: Int = 0, exceptionForBlocklistID: UUID? = nil, isPriority: Bool = false,
                schedule: RuleSchedule? = nil) {
        self.id = id; self.name = name; self.notes = notes; self.action = action; self.condition = condition
        self.isEnabled = isEnabled; self.createdAt = createdAt
        self.lastMatchedAt = lastMatchedAt; self.matchCount = matchCount; self.lifetime = lifetime; self.groupID = groupID
        self.sortOrder = sortOrder; self.exceptionForBlocklistID = exceptionForBlocklistID; self.isPriority = isPriority
        self.schedule = schedule
    }

    /// Whether the rule's schedule, if any, includes `date` in `timeZone`.
    public func isScheduled(at date: Date, in timeZone: TimeZone) -> Bool {
        schedule?.contains(date, in: timeZone) ?? true
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, notes, action, condition, isEnabled, createdAt, lastMatchedAt, matchCount, lifetime, groupID, sortOrder
        case exceptionForBlocklistID, isPriority, schedule
    }

    /// Tolerant decoding: rules saved before priority existed are not priority rules, and before schedules apply at all times.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
                  notes: try c.decode(String.self, forKey: .notes), action: try c.decode(RuleAction.self, forKey: .action),
                  condition: try c.decode(RuleCondition.self, forKey: .condition), isEnabled: try c.decode(Bool.self, forKey: .isEnabled),
                  createdAt: try c.decode(Date.self, forKey: .createdAt), lastMatchedAt: try c.decodeIfPresent(Date.self, forKey: .lastMatchedAt),
                  matchCount: try c.decode(Int.self, forKey: .matchCount), lifetime: try c.decode(RuleLifetime.self, forKey: .lifetime),
                  groupID: try c.decode(UUID.self, forKey: .groupID), sortOrder: try c.decode(Int.self, forKey: .sortOrder),
                  exceptionForBlocklistID: try c.decodeIfPresent(UUID.self, forKey: .exceptionForBlocklistID),
                  isPriority: try c.decodeIfPresent(Bool.self, forKey: .isPriority) ?? false,
                  schedule: try c.decodeIfPresent(RuleSchedule.self, forKey: .schedule))
    }

    public func title(appGroups: [AppGroup] = []) -> String {
        let who: String
        switch condition.app {
        case .any: who = "all"
        case .app(let a): who = a.name
        case .group(let id): who = (appGroups.first { $0.id == id }?.name ?? "app group") + " (group)"
        case .appleServices: who = AppleServices.title
        }
        return "\(action.title) \(who) → \(condition.server.phrase)"
    }

    public func displayName(appGroups: [AppGroup] = []) -> String { name.isEmpty ? title(appGroups: appGroups) : name }
}
