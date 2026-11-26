import Foundation
import EgronCore

// MARK: - Read-only queries (all synchronous)

extension AppModel {
    // MARK: Connections

    /// Flows whose last activity is inside `range`, matching `searchText` (app, host, address, port, protocol and,
    /// when `settings.showLocations` is on, city and country). Pass `applySearch: false` to ignore the search field.
    public func connectionsInRange(_ range: TrafficRange, applySearch: Bool = false, now: Date = Date()) -> [Connection] {
        let base = connectionsSince(now.addingTimeInterval(-range.duration))
        return applySearch ? base.filter(matchesSearch) : Array(base)
    }

    /// The flows with activity at or after `date`: the head of `connections`, which is ordered by last activity, so
    /// it is found by binary search instead of testing every stored flow.
    public func connectionsSince(_ date: Date) -> ArraySlice<Connection> {
        let list = connections
        var low = 0, high = list.count
        while low < high {
            let mid = (low + high) / 2
            if list[mid].lastSeen >= date { low = mid + 1 } else { high = mid }
        }
        return list[..<low]
    }

    /// Flows in the monitor range, filtered by the search text.
    public var filteredConnections: [Connection] { connectionsInRange(monitorRange, applySearch: true) }

    /// True when `connection` matches the current `searchText` (always true when it is empty).
    public func matchesSearch(_ c: Connection) -> Bool {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        var hay = [c.app.name, c.endpoint.host ?? "", c.endpoint.ip, String(c.endpoint.port), c.endpoint.transport.title,
                   PortServices.name(for: c.endpoint.port) ?? ""]
        // Locations the user chose not to see are not searchable either.
        if settings.showLocations { hay += [c.endpoint.geo?.city ?? "", c.endpoint.geo?.country ?? "", c.endpoint.geo?.countryCode ?? ""] }
        return hay.contains { $0.lowercased().contains(q) }
    }

    /// Flows grouped for the Network Monitor, ordered by most recent activity.
    public func connectionGroups(by grouping: ConnectionGrouping, range: TrafficRange? = nil, applySearch: Bool = true) -> [ConnectionGroup] {
        let list = connectionsInRange(range ?? monitorRange, applySearch: applySearch)
        var buckets: [String: [Connection]] = [:]
        var order: [String] = []
        func key(_ c: Connection) -> String {
            switch grouping {
            case .apps: c.app.id
            case .domains: DomainName.baseDomain(of: c.endpoint.displayHost)
            case .countries: c.endpoint.geo?.countryCode ?? "??"
            }
        }
        for c in list { let k = key(c); if buckets[k] == nil { order.append(k) }; buckets[k, default: []].append(c) }
        return order.map { k in
            let cs = buckets[k]!
            let first = cs[0]
            let title: String
            switch grouping {
            case .apps: title = first.app.name
            case .domains: title = k
            case .countries: title = first.endpoint.geo?.country ?? "Unknown location"
            }
            let countries = Set(cs.compactMap { $0.endpoint.geo?.countryCode })
            let location: String
            if grouping == .countries { location = "\(cs.count) \(cs.count == 1 ? "server" : "servers")" }
            else if countries.count > 1 { location = "\(countries.count) countries" }
            else { location = first.endpoint.geo?.longName.components(separatedBy: ", ").last ?? "Unknown" }
            return ConnectionGroup(id: "\(grouping.rawValue):\(k)", grouping: grouping, title: title,
                                   app: grouping == .apps ? first.app : nil, countryCode: grouping == .countries ? k : nil, connections: cs,
                                   bytesSent: cs.reduce(0) { $0 + $1.bytesSent }, bytesReceived: cs.reduce(0) { $0 + $1.bytesReceived },
                                   totalConnections: cs.reduce(0) { $0 + $1.connectionCount }, lastSeen: cs.map(\.lastSeen).max() ?? .distantPast,
                                   isLive: cs.contains { $0.isLive }, verdict: aggregate(cs), locationSummary: location)
        }
    }

    func aggregate(_ cs: [Connection]) -> RuleBadge.Kind {
        let denied = cs.filter(\.isDenied).count
        return denied == 0 ? .allowed : (denied == cs.count ? .denied : .mixed)
    }

    /// The stored flow with this id. Reading it in a view body subscribes the view to `connections`, so it follows
    /// the flow's updates (the flow table itself is not observed).
    public func connection(id: String?) -> Connection? {
        _ = connections
        return id.flatMap { flows[$0] }
    }

    /// "Header" line for the monitor: "38 apps, 142 connections, last hour".
    public var monitorSummary: String {
        let list = connectionsSince(Date().addingTimeInterval(-monitorRange.duration))
        let apps = Set(list.map(\.app.id)).count
        return "\(apps) \(apps == 1 ? "app" : "apps"), \(list.count) \(list.count == 1 ? "connection" : "connections"), \(monitorRange.title.lowercased())"
    }

    // MARK: Rules

    /// Rules of a group in display order.
    public func rules(in group: RuleGroup) -> [Rule] {
        rules.filter { $0.groupID == group.id }.sorted { $0.sortOrder != $1.sortOrder ? $0.sortOrder < $1.sortOrder : $0.createdAt < $1.createdAt }
    }

    public func group(id: UUID) -> RuleGroup? { groups.first { $0.id == id } }
    public func rule(id: UUID?) -> Rule? { id.flatMap { id in rules.first { $0.id == id } } }
    /// The group new rules go to ("My Rules", else the first group).
    public var defaultGroup: RuleGroup? {
        groups.first { $0.name == "My Rules" } ?? groups.first
    }

    /// "Allow Slack → any server in slack.com" (or the rule's own name when it has one).
    public func ruleTitle(_ rule: Rule) -> String { rule.displayName(appGroups: appGroups) }
    /// The generated title, ignoring any custom name.
    public func ruleSentence(_ rule: Rule) -> String { rule.title(appGroups: appGroups) }

    /// Housekeeping suggestions ("Tidy Up"). Analysed once per rules revision (and at most every 30 seconds, because
    /// "unused" and expiry depend on the clock); the Rules screen calls this per row.
    public var ruleSuggestions: [RuleSuggestion] {
        refreshAnalysisCache()
        if let cached = analysisCache.suggestions { return cached }
        let fresh = RuleAnalyzer.suggestions(rules: rules, groups: groups, appInstalled: appInstalled)
        analysisCache.suggestions = fresh
        analysisCache.byRule = Dictionary(fresh.map { ($0.ruleID, $0.kind) }, uniquingKeysWith: { a, _ in a })
        return fresh
    }
    public func suggestion(for rule: Rule) -> RuleSuggestionKind? {
        _ = ruleSuggestions
        return analysisCache.byRule[rule.id]
    }
    /// "How this rule is evaluated" text for the Rules inspector (cached with the suggestions).
    public func explanation(for rule: Rule) -> String {
        refreshAnalysisCache()
        if let text = analysisCache.explanations[rule.id] { return text }
        let text = RuleAnalyzer.explanation(for: rule, in: rules, groups: groups, appGroups: appGroups, appInstalled: appInstalled)
        analysisCache.explanations[rule.id] = text
        return text
    }

    private func refreshAnalysisCache() {
        _ = (rules, groups, appGroups)   // a cache hit must still subscribe the caller to rule changes
        let now = Date()
        guard analysisCache.revision != analysisRevision || now.timeIntervalSince(analysisCache.computedAt) > 30 else { return }
        analysisCache = AnalysisCache(revision: analysisRevision, computedAt: now)
    }
    /// Profiles that enable the rule's group, for "Profiles: All profiles" / "Home, Office".
    public func profilesIncluding(group: RuleGroup) -> [Profile] { profiles.filter { $0.enabledGroupIDs.contains(group.id) } }
    public func profileSummary(for group: RuleGroup) -> String {
        let ps = profilesIncluding(group: group)
        return ps.count == profiles.count ? "All profiles" : (ps.isEmpty ? "No profiles" : ps.map(\.name).joined(separator: ", "))
    }

    /// The rule, blocklist or default that decided `c`, with the inspector's text.
    public func matchedRule(for c: Connection) -> MatchedRuleInfo {
        let v = c.verdict
        if let id = v.matchedRuleID, let r = rule(id: id) {
            let g = group(id: r.groupID)?.name ?? "Rules"
            return MatchedRuleInfo(title: ruleSentence(r), meta: "\(g), \(Formatting.count(r.matchCount)) matches, since \(Formatting.shortDate(r.createdAt))",
                                   ruleID: r.id, blocklistID: nil, action: r.action)
        }
        if let id = v.matchedBlocklistID, let b = blocklists.first(where: { $0.id == id }) {
            return MatchedRuleInfo(title: v.reason, meta: "Blocklist “\(b.name)”, \(Formatting.count(b.blockedToday)) blocked today", ruleID: nil, blocklistID: id, action: .deny)
        }
        return MatchedRuleInfo(title: v.reason, meta: "No rule, \(mode.longTitle)", ruleID: nil, blocklistID: nil, action: v.action)
    }

    // MARK: Applications & map

    /// One row per application seen, most recently active first.
    public func applications(applySearch: Bool = false) -> [ApplicationSummary] {
        var byApp: [String: [Connection]] = [:]
        for c in connections { byApp[c.app.id, default: []].append(c) }
        var out: [ApplicationSummary] = byApp.map { _, cs in
            let app = cs[0].app
            let denied = cs.filter(\.isDenied)
            let deniedCount = denied.reduce(0) { $0 + $1.connectionCount }
            let total = cs.reduce(0) { $0 + $1.connectionCount }
            return ApplicationSummary(app: app, ruleCount: rules(for: app).count, flowCount: cs.count, totalConnections: total,
                                      allowedCount: total - deniedCount, deniedCount: deniedCount,
                                      bytesSent: cs.reduce(0) { $0 + $1.bytesSent }, bytesReceived: cs.reduce(0) { $0 + $1.bytesReceived },
                                      lastSeen: cs.map(\.lastSeen).max(), isLive: cs.contains { $0.isLive }, verdict: aggregate(cs))
        }
        if applySearch {
            let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
            if !q.isEmpty { out = out.filter { $0.app.name.lowercased().contains(q) || ($0.app.bundleID ?? "").lowercased().contains(q) } }
        }
        return out.sorted { ($0.lastSeen ?? .distantPast) > ($1.lastSeen ?? .distantPast) }
    }

    /// Rules that target one application: a rule naming that app, or a rule for an application group that contains
    /// it. Rules that apply to every app are not included (they belong to no app in particular).
    public func rules(for app: AppIdentity) -> [Rule] {
        rules.filter { rule in
            switch rule.condition.app {
            case .any: false
            case .app(let ref): ref.matches(app)
            case .group(let id): appGroups.first { $0.id == id }?.contains(app) ?? false
            }
        }
    }

    /// Rules that target the application group (they stop matching when the group is deleted).
    public func rules(targeting group: AppGroup) -> [Rule] {
        rules.filter { if case .group(let id) = $0.condition.app { id == group.id } else { false } }
    }

    /// The rule the Applications screen's "Allow all" / "Deny all" creates or updates for `app`: any server, any
    /// port. Allow covers outgoing connections only (incoming stays under the profile's incoming default); Deny
    /// covers both directions.
    public func appWideCondition(for app: AppIdentity, action: RuleAction) -> RuleCondition {
        RuleCondition(app: .app(app.ref()), server: .any, port: .any, transport: .any,
                      direction: action == .deny ? .both : .outgoing, interface: .any)
    }

    /// The existing permanent, user-made rule with exactly the app-wide condition for `action`, if any.
    public func appWideRule(for app: AppIdentity, action: RuleAction) -> Rule? {
        let cond = appWideCondition(for: app, action: action)
        return rules.first { $0.lifetime == .forever && $0.condition == cond }
    }

    /// Per-country totals for the Map and Traffic screens, most connections first. `appID` filters to one app,
    /// `show` to allowed or denied connections only.
    public func countryStats(range: TrafficRange = .h24, appID: String? = nil, now: Date = Date()) -> [CountryStat] {
        var acc: [String: CountryStat] = [:]
        for c in connectionsInRange(range, now: now) where appID == nil || c.app.id == appID {
            guard let g = c.endpoint.geo, !g.isLocal else { continue }
            var s = acc[g.countryCode] ?? CountryStat(countryCode: g.countryCode, country: g.country, connections: 0, denied: 0, bytes: 0)
            s.connections += c.connectionCount
            if c.isDenied { s.denied += c.connectionCount }
            s.bytes += c.bytesSent + c.bytesReceived
            acc[g.countryCode] = s
        }
        return acc.values.sorted { $0.connections != $1.connections ? $0.connections > $1.connections : $0.countryCode < $1.countryCode }
    }

    /// City pins for the Map.
    public func mapPins(range: TrafficRange = .h24, appID: String? = nil, now: Date = Date()) -> [MapPin] {
        var acc: [String: MapPin] = [:]
        for c in connectionsInRange(range, now: now) where appID == nil || c.app.id == appID {
            guard let g = c.endpoint.geo, g.hasCoordinates else { continue }
            var p = acc[g.id] ?? MapPin(id: g.id, city: g.city, country: g.country, countryCode: g.countryCode, latitude: g.latitude, longitude: g.longitude, connections: 0, denied: 0)
            p.connections += c.connectionCount
            if c.isDenied { p.denied += c.connectionCount }
            acc[g.id] = p
        }
        return acc.values.sorted { $0.connections > $1.connections }
    }

    /// Flows to one country, most connections first (the Map's table).
    public func connections(inCountry code: String, range: TrafficRange = .h24, appID: String? = nil) -> [Connection] {
        connectionsInRange(range).filter { $0.endpoint.geo?.countryCode == code && (appID == nil || $0.app.id == appID) }
            .sorted { $0.connectionCount > $1.connectionCount }
    }

    // MARK: Traffic

    /// Cached, continuous series for a range (oldest first). Optionally for one app. Reading it in a view body
    /// refreshes the view when `trafficRevision` changes (at most once a second, and not while nothing happens).
    public func trafficSeries(for range: TrafficRange, appID: String? = nil, now: Date = Date()) -> [TrafficSample] {
        _ = trafficRevision
        return ledger.series(range, appID: appID, now: now)
    }

    /// Everything the Traffic screen shows, from the ledger and the flow table. Computed once per (range,
    /// application) and data change (at most once a second), so views may call it from `body`; reading it
    /// subscribes the view to `trafficRevision`.
    public func trafficReport(range: TrafficRange, appID: String? = nil) -> TrafficReport {
        _ = trafficRevision
        refreshTrafficCache()
        let key = TrafficCache.Key(range: range, appID: appID)
        if let hit = trafficCache.reports[key] { return hit }
        let report = makeTrafficReport(range: range, appID: appID, now: Date())
        trafficCache.reports[key] = report
        return report
    }

    /// Applications that have history in `range` or are known from connections, by name (the Traffic filter menu).
    public func trafficApplications(range: TrafficRange) -> [AppIdentity] {
        _ = trafficRevision
        refreshTrafficCache()
        if let hit = trafficCache.appChoices[range] { return hit }
        var seen = Set<String>()
        let choices = (ledger.topApps(range, limit: 500).map(\.app) + applications().map(\.app))
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        trafficCache.appChoices[range] = choices
        return choices
    }

    private func refreshTrafficCache() {
        _ = connections   // a cache hit must still subscribe the caller to flow changes
        if trafficCache.version != dataVersion { trafficCache = TrafficCache(version: dataVersion) }
    }

    func makeTrafficReport(range: TrafficRange, appID: String?, now: Date) -> TrafficReport {
        let since = now.addingTimeInterval(-range.duration)
        let showLocations = settings.showLocations
        var dests: [String: DestinationStat] = [:]
        for c in connectionsSince(since) where appID == nil || c.app.id == appID {
            let host = c.endpoint.displayHost
            var d = dests[host] ?? DestinationStat(host: host, countryCode: showLocations ? (c.endpoint.geo?.countryCode ?? "??") : "??", connections: 0, denied: false)
            d.connections += c.connectionCount
            d.denied = d.denied || c.isDenied
            dests[host] = d
        }
        let top = appID == nil ? ledger.topApps(range, now: now) : ledger.topApps(range, limit: 50, now: now).filter { $0.app.id == appID }
        return TrafficReport(range: range, appID: appID, samples: ledger.series(range, appID: appID, now: now),
                             totals: ledger.totals(range, appID: appID, now: now), topApps: top,
                             topDestinations: dests.values.sorted { $0.connections > $1.connections }.prefix(7).map { $0 },
                             countries: showLocations ? countryStats(range: range, appID: appID, now: now) : [])
    }

    /// The most recent denied connections (menu bar "Recently Denied").
    public func recentlyDenied(limit: Int = 3) -> [Connection] {
        connections.filter(\.isDenied).prefix(limit).map { $0 }
    }

    /// Applications moving the most data right now (menu bar "Most Active Now"), with a 0...1 share of the busiest.
    public func mostActive(limit: Int = 3) -> [(app: AppIdentity, rate: Double, share: Double)] {
        let ranked = appRates.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(limit)
        let top = ranked.first?.value ?? 1
        return ranked.compactMap { id, rate in
            guard let app = connections.first(where: { $0.app.id == id })?.app else { return nil }
            return (app, rate, rate / top)
        }
    }

    // MARK: Blocklists

    /// Entries of all enabled blocklists, and which list (if any) blocks `query`. Pure lookup, nothing leaves the Mac.
    public func checkBlocklists(_ query: String) -> BlocklistCheck {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return .empty }
        let isIP = IPAddress(q) != nil
        func hit(in list: Blocklist) -> BlocklistEntry? {
            let single = Blocklist(name: list.name, source: list.source, entries: list.entries)
            guard let h = BlocklistIndex(lists: [single]).match(host: isIP ? nil : q, ip: isIP ? q : nil) else { return nil }
            return list.entries.first { $0.value == h.entry }
        }
        for list in blocklists where list.isEnabled { if let e = hit(in: list) { return .blocked(listName: list.name, entry: e.value) } }
        for list in blocklists where !list.isEnabled { if hit(in: list) != nil { return .onDisabledList(listName: list.name) } }
        return .clear
    }

    /// Profiles that use a blocklist ("Home, Office, Public Wi-Fi" / "All profiles").
    public func profileSummary(for list: Blocklist) -> String {
        let ps = profiles.filter { $0.enabledBlocklistIDs.contains(list.id) }
        return ps.count == profiles.count ? "All profiles" : (ps.isEmpty ? "No profiles" : ps.map(\.name).joined(separator: ", "))
    }
    /// Allow rules that are exceptions to `list`.
    public func exceptions(for list: Blocklist) -> [Rule] { rules.filter { $0.exceptionForBlocklistID == list.id } }

    /// Active entries across enabled lists and blocked today (Blocklists header).
    public var blocklistTotals: (lists: Int, activeEntries: Int, blockedToday: Int) {
        let on = blocklists.filter(\.isEnabled)
        return (blocklists.count, on.reduce(0) { $0 + $1.entryCount }, on.reduce(0) { $0 + $1.blockedToday })
    }
}
