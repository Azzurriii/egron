import Foundation

/// Deterministic rule evaluation. No I/O beyond `countryOf`, no clock reads (time is a parameter), no randomness.
///
/// ## Precedence (highest first)
///
/// A connection is first filtered down to the rules that *apply*:
/// 1. disabled rules are skipped; rules in disabled groups are skipped;
/// 2. rules in groups the **active profile** does not enable are skipped (no profile = every group applies);
/// 3. expired temporary rules (`RuleLifetime.until(date)` in the past) are skipped, and so are scheduled rules
///    outside their window (`Rule.schedule`, read in `timeZone`);
/// 4. rules whose conditions do not match the connection are skipped.
///
/// Among the remaining rules (and the matching blocklist entry, which acts as an any-app, any-port deny rule at
/// the specificity of the entry), the winner is chosen by, in order:
/// 0. **A priority rule beats one that is not** (`Rule.isPriority`). Blocklist entries are never priority.
/// 1. **More specific beats broader.** Specificity compares lexicographically: server (host or single IP >
///    domain, deeper domain first > CIDR, longer prefix first > country, fewer first > any), then port (single > range > any), then
///    application (specific app > app group > any app), then the count of transport/direction/interface conditions.
/// 2. **At equal specificity a user rule beats a blocklist entry.** This is how "exceptions" to a blocklist
///    work: an allow rule for the same domain wins, but a broader allow ("Allow Safari → any server") loses to
///    a blocklist entry for a specific domain.
/// 3. **Deny beats ask beats allow.**
/// 4. Newest `createdAt`, then rule id (so the result is total and stable).
///
/// The system DHCP client is allowed before any of this (`Verdict.Source.systemEssential`): its server replies
/// arrive as incoming flows, and denying them leaves the Mac with no IPv4 address on a network it joins.
///
/// If nothing applies the default is: outgoing → the `OperatingMode` (ask / allow / deny); incoming → allowed
/// when it comes from the local network and `allowIncomingFromLocalNetwork` is on (as Little Snitch's factory rules
/// do), else the active profile's incoming default (allow if there is no profile).
public struct RuleEngine: Sendable {
    public struct Configuration: Sendable, Codable {
        public var rules: [Rule]
        public var groups: [RuleGroup]
        public var blocklists: [Blocklist]
        public var appGroups: [AppGroup]
        public var profile: Profile?
        public var mode: OperatingMode
        /// Outside Lockdown, false allows everything (`Verdict.Source.filterDisabled`).
        public var filterEnabled: Bool
        /// Incoming connections no rule decides are allowed from the local network (`ConnectionRequest.isFromLocalNetwork`).
        public var allowIncomingFromLocalNetwork: Bool
        /// Outside Lockdown, a pause allows every connection (`Verdict.Source.paused`).
        public var pause: FilterPause?
        public var lockdown: Bool
        /// In Alert mode, a connection no rule decides is denied instead of allowed while no app is connected to ask.
        public var denyWhenNoAppToAsk: Bool

        public init(rules: [Rule] = [], groups: [RuleGroup] = [], blocklists: [Blocklist] = [], appGroups: [AppGroup] = [],
                    profile: Profile? = nil, mode: OperatingMode = .alert, filterEnabled: Bool = true,
                    allowIncomingFromLocalNetwork: Bool = true, pause: FilterPause? = nil, lockdown: Bool = false,
                    denyWhenNoAppToAsk: Bool = false) {
            self.rules = rules; self.groups = groups; self.blocklists = blocklists; self.appGroups = appGroups
            self.profile = profile; self.mode = mode; self.filterEnabled = filterEnabled
            self.allowIncomingFromLocalNetwork = allowIncomingFromLocalNetwork; self.pause = pause
            self.lockdown = lockdown; self.denyWhenNoAppToAsk = denyWhenNoAppToAsk
        }

        /// The verdict for a connection the engine would ask about (`RuleAction.ask`) while no app is connected to
        /// show the alert. It is allowed, or denied in Alert mode when `denyWhenNoAppToAsk` is on. Lookups by the
        /// system resolver stay allowed, since without them apps with allow rules could not connect by name.
        public func verdictWithoutApp(for app: AppIdentity, direction: TrafficDirection) -> Verdict {
            let isLookup = app.isSystemResolver && direction == .outgoing
            return mode == .alert && denyWhenNoAppToAsk && !isLookup
                ? Verdict(action: .deny, source: .modeDefault(mode), reason: .egronNotRunningDenied)
                : Verdict(action: .allow, source: .modeDefault(mode), reason: .egronNotRunning)
        }

        private enum CodingKeys: String, CodingKey {
            case rules, groups, blocklists, appGroups, profile, mode, filterEnabled, allowIncomingFromLocalNetwork, pause, lockdown
            case denyWhenNoAppToAsk
        }

        /// Tolerant decoding: a configuration saved by an older version allows the local network, and allows what it
        /// cannot ask about.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(rules: try c.decode([Rule].self, forKey: .rules), groups: try c.decode([RuleGroup].self, forKey: .groups),
                      blocklists: try c.decode([Blocklist].self, forKey: .blocklists), appGroups: try c.decode([AppGroup].self, forKey: .appGroups),
                      profile: try c.decodeIfPresent(Profile.self, forKey: .profile), mode: try c.decode(OperatingMode.self, forKey: .mode),
                      filterEnabled: try c.decode(Bool.self, forKey: .filterEnabled),
                      allowIncomingFromLocalNetwork: try c.decodeIfPresent(Bool.self, forKey: .allowIncomingFromLocalNetwork) ?? true,
                      pause: try c.decodeIfPresent(FilterPause.self, forKey: .pause),
                      lockdown: try c.decodeIfPresent(Bool.self, forKey: .lockdown) ?? false,
                      denyWhenNoAppToAsk: try c.decodeIfPresent(Bool.self, forKey: .denyWhenNoAppToAsk) ?? false)
        }
    }

    public let configuration: Configuration
    private let activeGroupIDs: Set<UUID>
    // Store offsets into configuration.rules, never copies of rules or cached decisions.
    private var byHost: [String: [Int]] = [:]
    private var byDomain: [String: [Int]] = [:]
    private var byCountry: [String: [Int]] = [:]
    private var otherRules: [Int] = []
    private let blocklistIndex: BlocklistIndex
    /// The list versions `blocklistIndex` was built from, in order, so a later engine can reuse it.
    private let indexedLists: [BlocklistVersion]
    private let blocklistNames: [UUID: String]
    /// The zone scheduled rules read their times in. Follows the Mac's setting as it changes; tests set a fixed one.
    public var timeZone: TimeZone = .autoupdatingCurrent
    /// Where country rules look addresses up. Without it they match nothing.
    let countryOf: CountryLookup?

    /// - Parameter previous: An engine whose blocklist index is reused when the active lists are the same versions,
    ///   so a rule change does not rebuild an index of hundreds of thousands of entries.
    public init(_ configuration: Configuration, reusing previous: RuleEngine? = nil, countryOf: CountryLookup?) {
        self.configuration = configuration
        self.countryOf = countryOf
        let profile = configuration.profile
        self.activeGroupIDs = Set(configuration.groups.filter { g in
            g.isEnabled && (profile == nil || profile!.enabledGroupIDs.contains(g.id))
        }.map(\.id))
        let enabledGroups = activeGroupIDs
        let activeLists = configuration.blocklists.filter { l in
            if let owner = l.ruleGroupID, !enabledGroups.contains(owner) { return false }
            return l.isEnabled && (profile == nil || profile!.enabledBlocklistIDs.contains(l.id))
        }
        let versions = activeLists.map(\.version)
        if let previous, previous.indexedLists == versions {
            self.blocklistIndex = previous.blocklistIndex
        } else {
            self.blocklistIndex = BlocklistIndex(lists: activeLists)
        }
        self.indexedLists = versions
        self.blocklistNames = Dictionary(configuration.blocklists.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        for (i, rule) in configuration.rules.enumerated() where rule.isEnabled && activeGroupIDs.contains(rule.groupID) {
            switch rule.condition.server {
            case .host(let name): byHost[DomainName.normalize(name), default: []].append(i)
            case .domain(let name): byDomain[DomainName.normalize(name), default: []].append(i)
            case .country(let codes): for code in codes { byCountry[code, default: []].append(i) }
            case .any, .appleDomains, .cidr: otherRules.append(i)
            }
        }
    }

    public init(rules: [Rule] = [], groups: [RuleGroup] = [], blocklists: [Blocklist] = [], appGroups: [AppGroup] = [],
                profile: Profile? = nil, mode: OperatingMode = .alert, filterEnabled: Bool = true,
                allowIncomingFromLocalNetwork: Bool = true, lockdown: Bool = false, countryOf: CountryLookup? = nil) {
        self.init(Configuration(rules: rules, groups: groups, blocklists: blocklists, appGroups: appGroups,
                                profile: profile, mode: mode, filterEnabled: filterEnabled,
                                allowIncomingFromLocalNetwork: allowIncomingFromLocalNetwork, lockdown: lockdown),
                  countryOf: countryOf)
    }

    /// Visit enabled candidates without allocating a results array. Lifetime, schedule, identity
    /// and the full condition are still checked at decision time.
    func forEachCandidate(for request: ConnectionRequest, country: String?, _ visit: (Rule) -> Void) {
        func consider(_ indices: [Int]) {
            for i in indices { visit(configuration.rules[i]) }
        }
        consider(otherRules)
        if let country, let rules = byCountry[country] { consider(rules) }
        if let host = request.host {
            if let exact = byHost[host] { consider(exact) }
            // Bound suffix hashing even for malformed, arbitrarily long input. Let the original
            // matcher handle such hosts, including any rules with nonstandard domain lengths.
            if !byDomain.isEmpty && host.utf8.count > 253 {
                for indices in byDomain.values { consider(indices) }
            } else if !byDomain.isEmpty {
                var suffix = DomainName.normalize(host)[...]
                while !suffix.isEmpty {
                    if let rules = byDomain[String(suffix)] { consider(rules) }
                    guard let dot = suffix.firstIndex(of: ".") else { break }
                    suffix = suffix[suffix.index(after: dot)...]
                }
            }
        }
    }

    public func evaluate(_ request: ConnectionRequest, now: Date = Date()) -> Verdict {
        let cfg = configuration
        guard cfg.filterEnabled || cfg.lockdown else {
            return Verdict(action: .allow, source: .filterDisabled, reason: .filterOff)
        }
        if Self.isSystemDHCP(request) {
            return Verdict(action: .allow, source: .systemEssential, reason: .systemDHCP)
        }
        if cfg.lockdown {
            if request.ip.flatMap(IPAddress.init)?.isLoopback == true {
                return Verdict(action: .allow, source: .systemEssential, reason: .lockdownLoopback)
            }
            return Verdict(action: .deny, source: .lockdown, reason: .lockdown)
        }
        if let pause = cfg.pause, pause.isActive(at: now) {
            let until = pause.until.map { "until " + $0.formatted(date: .omitted, time: .shortened) } ?? "until the Mac restarts"
            return Verdict(action: .allow, source: .paused, reason: "Protection is paused \(until), so every connection is allowed")
        }
        var best: Candidate?
        var programChanged = false
        let country = country(of: request)
        forEachCandidate(for: request, country: country) { rule in
            guard !rule.lifetime.isExpired(at: now) else { return }
            if matches(rule.condition, request, country: country) && rule.isScheduled(at: now, in: timeZone) {
                let c = Candidate.rule(rule)
                if best == nil || c.beats(best!) { best = c }
            } else if best == nil, !programChanged, case .app(var ref) = rule.condition.app,
                      ref.isChangedProgram(request.app) {
                // Explain a default verdict only if the previous build would have matched.
                ref.pinnedHash = nil
                var condition = rule.condition
                condition.app = .app(ref)
                programChanged = matches(condition, request, country: country) && rule.isScheduled(at: now, in: timeZone)
            }
        }
        if request.direction == .outgoing, let hit = blocklistIndex.match(host: request.host, ip: request.ip) {
            let c = Candidate.blocklist(hit)
            if best == nil || c.beats(best!) { best = c }
        }
        if let best {
            switch best {
            case .rule(let rule):
                return Verdict(action: rule.action, source: .rule(rule.id), reason: rule.title(appGroups: cfg.appGroups))
            case .blocklist(let hit):
                let name = blocklistNames[hit.listID] ?? "blocklist"
                return Verdict(action: .deny, source: .blocklist(id: hit.listID, entry: hit.entry),
                               reason: "Blocked by blocklist “\(name)” (matches \(hit.entry))")
            }
        }
        if request.direction == .incoming {
            if cfg.allowIncomingFromLocalNetwork && request.isFromLocalNetwork {
                return Verdict(action: .allow, source: .localNetworkIncoming, reason: .localNetworkAllowed)
            }
            let a = cfg.profile?.incomingDefault.action ?? .allow
            return Verdict(action: a, source: .incomingDefault, reason: a == .allow ? .incomingAllowed : .incomingDenied,
                           programChanged: programChanged)
        }
        let reason: VerdictReason = switch cfg.mode { case .alert: .alertMode; case .silentAllow: .silentAllow; case .silentDeny: .silentDeny }
        return Verdict(action: cfg.mode.defaultAction, source: .modeDefault(cfg.mode), reason: reason, programChanged: programChanged)
    }

    static let systemDHCPClientPath = "/usr/libexec/configd"

    /// DHCP between the Apple-signed system network daemon and a DHCP server: UDP with the server on port 67
    /// (IPv4) or 547 (DHCPv6), either direction.
    static func isSystemDHCP(_ r: ConnectionRequest) -> Bool {
        r.app.path == systemDHCPClientPath && r.app.signing.kind == .appleSystem
            && r.transport == .udp && (r.port == 67 || r.port == 547)
    }

    /// Rules that pass the enabled / group / profile / expiry / schedule filters and whose conditions match.
    public func applicableRules(for request: ConnectionRequest, now: Date) -> [Rule] {
        let country = country(of: request)
        return configuration.rules.filter { rule in
            rule.isEnabled && activeGroupIDs.contains(rule.groupID) && !rule.lifetime.isExpired(at: now)
                && matches(rule.condition, request, country: country) && rule.isScheduled(at: now, in: timeZone)
        }
    }

    /// The country of the remote address, `nil` when only a host name is known or no active rule names a country.
    /// Looked up once per decision, however many country rules there are.
    private func country(of r: ConnectionRequest) -> String? {
        guard !byCountry.isEmpty, let countryOf, let ip = r.ip.flatMap(IPAddress.init) else { return nil }
        return countryOf(ip)
    }

    private func matches(_ c: RuleCondition, _ r: ConnectionRequest, country: String?) -> Bool {
        switch c.app {
        case .any: break
        case .app(let ref): if !ref.matches(r.app) { return false }
        case .group(let id):
            guard let g = configuration.appGroups.first(where: { $0.id == id }), g.contains(r.app) else { return false }
        case .appleServices: if !AppleServices.matches(r.app, host: r.host) { return false }
        }
        switch c.server {
        case .any: break
        case .host(let h): guard let host = r.host, DomainName.normalize(h) == host else { return false }
        case .domain(let d): guard let host = r.host, DomainName.matches(host: host, domain: d) else { return false }
        case .cidr(let range):
            guard let ip = r.ip.flatMap(IPAddress.init), range.contains(ip) else { return false }
        case .country(let codes): guard let country, codes.contains(country) else { return false }
        case .appleDomains: guard let host = r.host, AppleServices.isAppleDomain(host) else { return false }
        }
        return c.port.matches(r.port) && c.transport.matches(r.transport) && c.direction.matches(r.direction) && c.interface.matches(r.interface)
    }

    /// Whether `a` decides a connection that both rules match.
    static func takesPrecedence(_ a: Rule, over b: Rule) -> Bool { Candidate.rule(a).beats(.rule(b)) }

    private enum Candidate {
        case rule(Rule)
        case blocklist(BlocklistIndex.Hit)

        // No need to count domain labels or rank conditions unless two candidates compete.
        var spec: Specificity {
            switch self {
            case .rule(let rule): rule.condition.specificity
            case .blocklist(let hit): hit.specificity
            }
        }

        var isUser: Bool { if case .rule = self { true } else { false } }
        var isPriority: Bool { if case .rule(let r) = self { r.isPriority } else { false } }
        var actionRank: Int {
            switch self {
            case .blocklist: 2
            case .rule(let r): r.action == .deny ? 2 : (r.action == .ask ? 1 : 0)
            }
        }
        var created: Date { if case .rule(let r) = self { r.createdAt } else { .distantPast } }
        var tieID: String { if case .rule(let r) = self { r.id.uuidString } else { "" } }

        func beats(_ o: Candidate) -> Bool {
            if isPriority != o.isPriority { return isPriority }
            let lhs = spec, rhs = o.spec
            if lhs != rhs { return lhs > rhs }
            if isUser != o.isUser { return isUser }
            if actionRank != o.actionRank { return actionRank > o.actionRank }
            if created != o.created { return created > o.created }
            return tieID > o.tieID
        }
    }
}

extension RuleEngine {
    public struct ActionChange: Sendable, Identifiable {
        public let id: Int
        public let before: RuleAction
        public let after: RuleAction
    }

    /// Compare the active policy with one edit at each flow's decision time. Both sides use
    /// the same profile and country database, regardless of the recorded one-time answer.
    public func impact(of draft: Rule, on flows: ArraySlice<Connection>) async throws -> [ActionChange] {
        var proposed = configuration
        let old = proposed.rules.first { $0.id == draft.id }
        proposed.rules.removeAll { $0.id == draft.id }
        proposed.rules.append(draft)
        var edited = RuleEngine(proposed, reusing: self, countryOf: countryOf)
        edited.timeZone = timeZone
        let next = edited
        // Reject unrelated hosts before copying identities or constructing requests.
        let onlyHost: String?
        if old == nil, case .host(let host) = draft.condition.server {
            onlyHost = DomainName.normalize(host)
        } else { onlyHost = nil }
        let workers = ProcessInfo.processInfo.activeProcessorCount
        let width = max(1, (flows.count + workers - 1) / workers)
        return try await withThrowingTaskGroup(of: [ActionChange].self) { group in
            for start in stride(from: flows.startIndex, to: flows.endIndex, by: width) {
                let range = start..<min(start + width, flows.endIndex)
                group.addTask {
                    var result = [ActionChange]()
                    for i in range {
                        try Task.checkCancellation()
                        if let onlyHost, flows[i].endpoint.host.map(DomainName.normalize) != onlyHost { continue }
                        let c = flows[i]
                        if c.verdict.source == .systemEssential { continue }
                        let request = ConnectionRequest(app: c.app, endpoint: c.endpoint, direction: c.direction, interface: c.interface)
                        guard onlyHost != nil || next.matches(draft.condition, request, country: next.country(of: request))
                            || old.map({ matches($0.condition, request, country: country(of: request)) }) == true else { continue }
                        let time = c.establishedAt ?? c.firstSeen
                        let before = evaluate(request, now: time).action
                        let after = next.evaluate(request, now: time).action
                        if before != after { result.append(ActionChange(id: i, before: before, after: after)) }
                    }
                    return result
                }
            }
            var chunks = [[ActionChange]]()
            for try await chunk in group where !chunk.isEmpty { chunks.append(chunk) }
            return chunks.sorted { $0[0].id < $1[0].id }.flatMap { $0 }
        }
    }
}
