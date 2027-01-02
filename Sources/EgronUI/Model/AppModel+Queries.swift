import Foundation
import EgronCore

extension AppModel {
    // MARK: - Connections

    public func connectionsInRange(_ range: TrafficRange, applySearch: Bool = false, now: Date = Date()) -> [Connection] {
        let base = connectionsSince(now.addingTimeInterval(-range.duration))
        guard applySearch else { return Array(base) }
        let query = currentConnectionQuery()
        guard !query.isEmpty else { return Array(base) }
        let context = searchContext(for: query)
        return base.filter { query.matches($0, in: context) }
    }

    /// The connections active at some point in `interval`, newest activity first.
    public func connections(activeIn interval: ClosedRange<Date>) -> [Connection] {
        connectionsSince(interval.lowerBound).filter { $0.wasActive(in: interval) }
    }

    /// Selects a span from a traffic chart, widening the monitor's range first so its chart shows the span.
    public func selectTime(_ interval: ClosedRange<Date>, now: Date = Date()) {
        let age = now.timeIntervalSince(interval.lowerBound)
        if age > monitorRange.duration {
            monitorRange = TrafficRange.monitorRanges.first { $0.duration >= age } ?? .m12
        }
        timeSelection = interval
    }

    /// What the connection search looks at besides the connection, as the settings and visible columns say.
    /// Rule and blocklist names are looked up only when the query asks for them.
    func searchContext(for query: ConnectionQuery) -> ConnectionQuery.Context {
        var context = ConnectionQuery.Context(showLocations: settings.showLocations,
                                              searchesInterface: monitorColumns[visibility: "interface"] == .visible,
                                              countryNames: CountryNames.byCode)
        context.interfaceNames = NetworkInterface.Kind.titles
        if query.needsNames {
            context.ruleNames = Dictionary(rules.map { ($0.id, ruleTitle($0)) }, uniquingKeysWith: { a, _ in a })
            context.listNames = Dictionary(blocklists.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        }
        return context
    }

    /// Suggestions for the word being typed in the Network Monitor search field, from what is recorded.
    public func searchCompletions(for text: String) -> [ConnectionQuery.Completion] {
        ConnectionQuery.completions(for: text) { field in
            switch field {
            case .app: return recentSearchValues { $0.app.name }
            case .host: return recentSearchValues { $0.endpoint.host }
            case .ip: return recentSearchValues { $0.endpoint.ip }
            case .port: return recentSearchValues { String($0.endpoint.port) }
            case .proto: return TransportProtocol.allCases.map(\.rawValue)
            case .country: return settings.showLocations ? recentSearchValues { $0.endpoint.geo.flatMap { $0.isLocal ? nil : $0.localizedCountry } } : []
            case .city: return settings.showLocations ? recentSearchValues { $0.endpoint.geo.flatMap { $0.isLocal ? nil : $0.city } } : []
            case .verdict: return [RuleAction.allow.rawValue, RuleAction.deny.rawValue]
            case .rule: return rules.map(ruleTitle)
            case .list: return blocklists.map(\.name)
            case .dir: return ["in", "out"]
            }
        }
    }

    // Bound suggestions by recent flows, even when a chart selection spans a long history.
    private func recentSearchValues(_ value: (Connection) -> String?) -> [String] {
        if let span = timeSelection {
            return connectionsSince(span.lowerBound).lazy.filter { $0.wasActive(in: span) }
                .prefix(5_000).compactMap(value)
        }
        return connectionsSince(clock().addingTimeInterval(-monitorRange.duration)).prefix(5_000).compactMap(value)
    }

    /// The parser runs only when the trimmed search text changes, not once per connection.
    func currentConnectionQuery() -> ConnectionQuery {
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cached = connectionQueryCache, cached.text == text { return cached.query }
        let query = ConnectionQuery.parse(text)
        connectionQueryCache = (text, query)
        return query
    }

    public func connectionsSince(_ date: Date) -> ArraySlice<Connection> {
        let list = connections
        var low = 0, high = list.count
        while low < high {
            let mid = (low + high) / 2
            if list[mid].lastSeen >= date { low = mid + 1 } else { high = mid }
        }
        return list[..<low]
    }

    public var filteredConnections: [Connection] { connectionsInRange(monitorRange, applySearch: true) }

    public func matchesSearch(_ c: Connection) -> Bool {
        let query = currentConnectionQuery()
        return query.matches(c, in: searchContext(for: query))
    }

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
            case .countries: title = first.endpoint.geo?.localizedCountry ?? String(localized: "Unknown Location")
            }
            let location = GroupLocation.text(for: cs, groupedByCountry: grouping == .countries)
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

    /// Reads `connections` so views follow the flow's updates; the flow table itself is not observed.
    public func connection(id: String?) -> Connection? {
        _ = connections
        return id.flatMap { flows[$0] }
    }

    public var monitorSummary: String {
        let list = timeSelection.map { connections(activeIn: $0)[...] } ?? connectionsSince(Date().addingTimeInterval(-monitorRange.duration))
        let apps = Set(list.map(\.app.id)).count
        let span = timeSelection.map { TimeSelection.text($0) } ?? monitorRange.localizedPhrase
        return [String(localized: "\(apps) apps"), String(localized: "\(list.count) connections"), span].commaJoined
    }

    // MARK: - Rules

    public func rules(in group: RuleGroup) -> [Rule] {
        rules.filter { $0.groupID == group.id }.sorted { $0.sortOrder != $1.sortOrder ? $0.sortOrder < $1.sortOrder : $0.createdAt < $1.createdAt }
    }

    public func group(id: UUID) -> RuleGroup? { groups.first { $0.id == id } }
    public func rule(id: UUID?) -> Rule? { id.flatMap { id in rules.first { $0.id == id } } }
    public var defaultGroup: RuleGroup? {
        groups.first { $0.subscription == nil && $0.name == "My Rules" } ?? groups.first { $0.subscription == nil }
    }

    public func ruleTitle(_ rule: Rule) -> String { rule.localizedName(appGroups: appGroups) }
    public func ruleSentence(_ rule: Rule) -> String { rule.localizedTitle(appGroups: appGroups) }

    /// Recheck dynamic suggestions without repeating pairwise comparisons every 30 seconds.
    public var ruleSuggestions: [RuleSuggestion] {
        refreshAnalysisCache()
        _ = unusedRuleRevision
        if let cached = analysisCache.suggestions { return cached }
        let now = clock()
        let subscribed = Set(groups.filter { $0.subscription != nil }.map(\.id))
        let editable = subscribed.isEmpty ? rules : rules.filter { !subscribed.contains($0.groupID) }
        if analysisCache.redundantIDs == nil {
            analysisCache.redundantIDs = RuleAnalyzer.redundantRuleIDs(in: rules, groups: groups, profiles: profiles,
                                                                      hasBlocklists: hasActiveLists, now: now)
            analysisCache.nextExpiry = rules.compactMap { rule -> Date? in
                guard rule.isEnabled, case .until(let end) = rule.lifetime, end > now else { return nil }
                return end
            }.min() ?? .distantFuture
        }
        let fresh = RuleAnalyzer.suggestions(rules: editable, groups: groups, now: now,
                                             redundantIDs: analysisCache.redundantIDs, appInstalled: appInstalled)
        analysisCache.suggestions = fresh
        analysisCache.byRule = Dictionary(fresh.map { ($0.ruleID, $0.kind) }, uniquingKeysWith: { a, _ in a })
        return fresh
    }
    public func suggestion(for rule: Rule) -> RuleSuggestionKind? {
        _ = ruleSuggestions
        return analysisCache.byRule[rule.id]
    }
    public func explanation(for rule: Rule) -> String {
        refreshAnalysisCache()
        if let text = analysisCache.explanations[rule.id] { return text }
        let text = RuleAnalyzer.facts(about: rule, in: rules, groups: groups, profiles: profiles, hasBlocklists: hasActiveLists,
                                      now: clock(), appInstalled: appInstalled)
            .map { $0.localizedText(appGroups: appGroups) }.sentenceJoined
        analysisCache.explanations[rule.id] = text
        return text
    }

    private var hasActiveLists: Bool { blocklists.contains { $0.isEnabled && !$0.entries.isEmpty } }

    private func refreshAnalysisCache() {
        _ = (rules, groups, appGroups, profiles)   // subscribe the caller to rule changes even on a cache hit
        let now = clock()
        if analysisCache.revision != analysisRevision || analysisCache.hasBlocklists != hasActiveLists
            || now >= analysisCache.nextExpiry || now < analysisCache.computedAt {
            analysisCache = AnalysisCache(revision: analysisRevision, computedAt: now)
            analysisCache.hasBlocklists = hasActiveLists
        } else if now.timeIntervalSince(analysisCache.computedAt) >= 30 {
            analysisCache.computedAt = now
            analysisCache.suggestions = nil
            analysisCache.explanations.removeAll(keepingCapacity: true)
        }
    }
    public func profilesIncluding(group: RuleGroup) -> [Profile] { profiles.filter { $0.enabledGroupIDs.contains(group.id) } }
    public func profileSummary(for group: RuleGroup) -> String {
        let ps = profilesIncluding(group: group)
        return ps.count == profiles.count ? String(localized: "All profiles") : (ps.isEmpty ? String(localized: "No profiles") : ps.map(\.name).namesJoined)
    }

    /// The processes whose recorded connections `ruleID` decided, most connections first.
    public func processesMatched(by ruleID: UUID) -> [RuleProcessMatch] {
        var byApp: [String: RuleProcessMatch] = [:]
        for c in connections where c.verdict.matchedRuleID == ruleID {
            var m = byApp[c.app.id] ?? RuleProcessMatch(app: c.app, connections: 0, lastSeen: c.lastSeen)
            m.connections += c.connectionCount
            m.lastSeen = max(m.lastSeen, c.lastSeen)
            byApp[c.app.id] = m
        }
        return byApp.values.sorted { $0.connections != $1.connections ? $0.connections > $1.connections : $0.app.name < $1.app.name }
    }

    public func matchedRule(for c: Connection) -> MatchedRuleInfo {
        let v = c.verdict
        if let id = v.matchedRuleID, let r = rule(id: id) {
            let g = group(id: r.groupID)?.name ?? Route.rules.title
            return MatchedRuleInfo(title: ruleSentence(r), 
                                   meta: [g, String(localized: "\(stats(for: r).count) matches"), String(localized: "since \(TimeText.shortDate(r.createdAt))", comment: "The value is a date: “since 12 Oct”.")].commaJoined,
                                   ruleID: r.id, blocklistID: nil, action: r.action)
        }
        if let id = v.matchedBlocklistID, let b = blocklists.first(where: { $0.id == id }) {
            return MatchedRuleInfo(title: reasonText(v), meta: [String(localized: "Blocklist “\(b.name)”"), String(localized: "\(b.blockedToday) blocked today")].commaJoined, ruleID: nil, blocklistID: id, action: .deny)
        }
        return MatchedRuleInfo(title: reasonText(v), meta: [String(localized: "No rule"), mode.localizedLongTitle].commaJoined, ruleID: nil, blocklistID: nil, action: v.action)
    }

    // MARK: - Applications & map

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
        if applySearch { out = searched(out) }
        return out.sorted { ($0.lastSeen ?? .distantPast) > ($1.lastSeen ?? .distantPast) }
    }

    /// The applications that match the search field, in the order given.
    func searched(_ list: [ApplicationSummary]) -> [ApplicationSummary] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return list }
        return list.filter { $0.app.name.lowercased().contains(q) || ($0.app.bundleID ?? "").lowercased().contains(q) }
    }

    public func rules(for app: AppIdentity) -> [Rule] {
        rules.filter { rule in
            switch rule.condition.app {
            case .any: false
            case .app(let ref): ref.matches(app)
            case .group(let id): appGroups.first { $0.id == id }?.contains(app) ?? false
            case .appleServices: AppleServices.contains(app) || AppleServices.isSessionDaemon(app)
            }
        }
    }

    public func rules(targeting group: AppGroup) -> [Rule] {
        rules.filter { if case .group(let id) = $0.condition.app { id == group.id } else { false } }
    }

    /// The rule that "Allow all" or "Deny all" creates or updates for `app`: any server, any port. Allow covers
    /// outgoing connections only, leaving incoming under the profile's default; Deny covers both directions.
    public func appWideCondition(for app: AppIdentity, action: RuleAction) -> RuleCondition {
        RuleCondition(app: .app(app.ref()), server: .any, port: .any, transport: .any,
                      direction: action == .deny ? .both : .outgoing, interface: .any)
    }

    public func appWideRule(for app: AppIdentity, action: RuleAction) -> Rule? {
        let cond = appWideCondition(for: app, action: action)
        return rules.first { !isSubscribed($0) && $0.lifetime == .forever && $0.condition == cond }
    }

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

    public func mapPins(range: TrafficRange = .h24, appID: String? = nil, now: Date = Date()) -> [MapPin] {
        var acc: [String: MapPin] = [:]
        for c in connectionsInRange(range, now: now) where appID == nil || c.app.id == appID {
            guard let g = c.endpoint.geo, g.hasCoordinates else { continue }
            var p = acc[g.id] ?? MapPin(id: g.id, city: g.city, region: g.region, country: g.country, countryCode: g.countryCode, latitude: g.latitude, longitude: g.longitude, connections: 0, denied: 0)
            p.connections += c.connectionCount
            if c.isDenied { p.denied += c.connectionCount }
            acc[g.id] = p
        }
        return acc.values.sorted { $0.connections > $1.connections }
    }

    // MARK: - Traffic

    public func trafficSeries(for range: TrafficRange, appID: String? = nil, now: Date = Date()) -> [TrafficSample] {
        _ = trafficRevision
        return ledger.series(range, appID: appID, now: now)
    }

    public func trafficReport(range: TrafficRange, appID: String? = nil) -> TrafficReport {
        _ = trafficRevision
        refreshTrafficCache()
        let key = TrafficCache.Key(range: range, appID: appID)
        if let hit = trafficCache.reports[key] { return hit }
        let report = makeTrafficReport(range: range, appID: appID, now: Date())
        trafficCache.reports[key] = report
        return report
    }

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
        _ = connections   // subscribe the caller to flow changes even on a cache hit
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

    public func recentlyDenied(limit: Int = 3) -> [Connection] {
        Array(connections.lazy.filter(\.isDenied).prefix(limit))
    }

    public func mostActive(limit: Int = 3) -> [(app: AppIdentity, rate: Double, share: Double)] {
        let ranked = appRates.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(limit)
        let top = ranked.first?.value ?? 1
        return ranked.compactMap { id, rate in
            guard let app = connections.first(where: { $0.app.id == id })?.app else { return nil }
            return (app, rate, rate / top)
        }
    }

    // MARK: - Blocklists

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
        for list in blocklists where list.status == .reportOnly {
            if hit(in: list) != nil { return .reported(list.id, list.name) }
        }
        for list in blocklists where list.status == .off { if hit(in: list) != nil { return .onDisabledList(listName: list.name) } }
        return .clear
    }

    public func profileSummary(for list: Blocklist) -> String {
        let ps = profiles.filter { $0.enabledBlocklistIDs.contains(list.id) }
        return ps.count == profiles.count ? String(localized: "All profiles") : (ps.isEmpty ? String(localized: "No profiles") : ps.map(\.name).namesJoined)
    }
    public func exceptions(for list: Blocklist) -> [Rule] { rules.filter { $0.exceptionForBlocklistID == list.id } }

    public var blocklistTotals: (lists: Int, activeEntries: Int, blockedToday: Int) {
        let on = blocklists.filter(\.isEnabled)
        return (blocklists.count, on.reduce(0) { $0 + $1.entryCount }, on.reduce(0) { $0 + $1.blockedToday })
    }
}
