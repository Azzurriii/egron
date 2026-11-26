import SwiftUI
import Observation
import EgronCore

/// Derived state of the Network Monitor. Groups, sorts and filters the model's flows once per model change
/// (observation-driven, coalesced) instead of inside `body`. Grouping, filters and expansion live in `AppModel`
/// (they survive leaving the screen); this object holds only what is derived or tied to the visible table.
@MainActor @Observable
final class MonitorViewModel {
    // MARK: User-controlled state
    var sortOrder: [KeyPathComparator<MonitorRow>]
    /// Selected group row (server selection lives in `AppModel.selectedConnectionID`).
    var selectedGroupID: String?

    // MARK: Derived state
    private(set) var groups: [MonitorRow] = []
    private(set) var rowsByID: [String: MonitorRow] = [:]
    private(set) var connectionsByID: [String: Connection] = [:]
    private(set) var emptyReason: MonitorEmptyReason?
    private(set) var hasLoaded = false
    private(set) var now = Date()
    private var tick = 0

    @ObservationIgnored private var model: AppModel?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var lastSearch = ""
    @ObservationIgnored private var pendingReveal: String?

    init() {
        sortOrder = [KeyPathComparator(\MonitorRow.lastSeen, order: .reverse)]
    }

    var firstColumnTitle: String {
        switch model?.monitorGrouping ?? .apps {
        case .apps: "Application / Server"
        case .domains: "Domain / Server"
        case .countries: "Country / Server"
        }
    }

    // MARK: Lifecycle

    func start(model: AppModel) {
        stop()
        self.model = model
        generation += 1
        track()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self else { return }
                self.tick &+= 1
            }
        }
    }

    func stop() {
        generation += 1
        tickTask?.cancel(); tickTask = nil
        model = nil
    }

    /// Rebuilds, and re-arms itself for the next change of anything `rebuild` read.
    private func track() {
        guard let model else { return }
        let gen = generation
        let pass = withObservationTracking {
            rebuild(model)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == gen else { return }
                self.track()
            }
        }
        finish(pass)
    }

    /// Side effects of a rebuild. Run outside the tracking closure so that writing state such as the expanded
    /// groups does not make the next change of it trigger another full rebuild.
    private func finish(_ pass: RebuildPass) {
        guard let model else { return }
        if !model.monitorExpansionSeeded, let first = groups.first { model.monitorExpanded.insert(first.id); model.monitorExpansionSeeded = true }
        if pass.term != lastSearch {
            lastSearch = pass.term
            if !pass.term.isEmpty { model.monitorExpanded.formUnion(groups.map(\.id)) }
        }
        applyPendingReveal()
    }

    // MARK: Actions

    func isExpanded(_ id: String) -> Bool { model?.monitorExpanded.contains(id) ?? false }

    func setExpanded(_ id: String, _ value: Bool) {
        if value { model?.monitorExpanded.insert(id) } else { model?.monitorExpanded.remove(id) }
    }

    /// Expands the group holding `connectionID` once the rows containing it exist.
    func reveal(_ connectionID: String?) {
        pendingReveal = connectionID
        applyPendingReveal()
    }

    private func applyPendingReveal() {
        guard let id = pendingReveal else { return }
        if let g = groups.first(where: { group in group.servers.contains { $0.id == id } }) {
            model?.monitorExpanded.insert(g.id)
            pendingReveal = nil
        }
    }

    // MARK: Derivation

    private struct RebuildPass { var term: String }

    private func rebuild(_ model: AppModel) -> RebuildPass {
        _ = tick
        let now = Date()
        let range = model.monitorRange
        let grouping = model.settings.showLocations || model.monitorGrouping != .countries ? model.monitorGrouping : .apps
        let filters = model.monitorFilter
        let sortOrder = self.sortOrder + [KeyPathComparator(\MonitorRow.id)]
        let term = model.searchText.trimmingCharacters(in: .whitespaces)
        let all = model.connections

        // The lookup used by the inspector.
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let since = now.addingTimeInterval(-range.duration)
        let inRange = all.filter { $0.lastSeen >= since }
        let searched = term.isEmpty ? inRange : inRange.filter(model.matchesSearch)
        let visible = filters.isActive ? searched.filter(filters.accepts) : searched

        let reason: MonitorEmptyReason?
        if all.isEmpty { reason = .noConnections }
        else if inRange.isEmpty { reason = .outOfRange(range) }
        else if searched.isEmpty { reason = .noSearchResults(term) }
        else if visible.isEmpty { reason = .filtered }
        else { reason = nil }

        let built = Self.makeGroups(from: visible, grouping: grouping, sortOrder: sortOrder)
        var rows: [String: MonitorRow] = [:]
        for g in built { rows[g.id] = g; for s in g.servers { rows[s.id] = s } }

        self.now = now
        self.connectionsByID = byID
        self.groups = built
        self.rowsByID = rows
        self.emptyReason = reason
        self.hasLoaded = true
        return RebuildPass(term: term)
    }

    private static func makeGroups(from list: [Connection], grouping: ConnectionGrouping, sortOrder: [KeyPathComparator<MonitorRow>]) -> [MonitorRow] {
        func key(_ c: Connection) -> String {
            switch grouping {
            case .apps: c.app.id
            case .domains: DomainName.baseDomain(of: c.endpoint.displayHost)
            case .countries: c.endpoint.geo?.countryCode ?? "??"
            }
        }
        var buckets: [String: [Connection]] = [:]
        for c in list { buckets[key(c), default: []].append(c) }

        return buckets.map { k, cs -> MonitorRow in
            let first = cs[0]
            let title: String
            switch grouping {
            case .apps: title = first.app.name
            case .domains: title = k
            case .countries: title = first.endpoint.geo?.country ?? "Unknown Location"
            }
            let countries = Set(cs.compactMap { $0.endpoint.geo?.countryCode })
            let location: String
            if grouping == .countries { location = "\(cs.count) \(cs.count == 1 ? "server" : "servers")" }
            else if countries.count > 1 { location = "\(countries.count) countries" }
            else if let geo = first.endpoint.geo { location = geo.isLocal ? "Local network" : geo.country }
            else { location = "Unknown" }
            let denied = cs.filter(\.isDenied).count
            let servers = cs.map { serverRow($0, grouping: grouping) }.sorted(using: sortOrder)
            return MonitorRow(
                id: "\(grouping.rawValue):\(k)", kind: .group, grouping: grouping, title: title, subtitle: nil,
                app: grouping == .apps ? first.app : nil, countryCode: grouping == .countries ? k : nil,
                verdict: denied == 0 ? .allowed : (denied == cs.count ? .denied : .mixed), location: location,
                port: 0, portText: "", sent: cs.reduce(0) { $0 + $1.bytesSent }, received: cs.reduce(0) { $0 + $1.bytesReceived },
                lastSeen: cs.map(\.lastSeen).max() ?? .distantPast, isLive: cs.contains { $0.isLive }, isIncoming: false,
                childCount: cs.count, servers: servers, connection: nil)
        }.sorted(using: sortOrder)
    }

    private static func serverRow(_ c: Connection, grouping: ConnectionGrouping) -> MonitorRow {
        let geo = c.endpoint.geo
        return MonitorRow(
            id: c.id, kind: .server, grouping: grouping, title: c.endpoint.displayHost,
            subtitle: grouping == .apps ? nil : c.app.name, app: c.app, countryCode: geo?.countryCode,
            verdict: c.isDenied ? .denied : .allowed,
            location: geo.map { $0.isLocal ? "Local network" : $0.shortName } ?? "Unknown",
            port: Int(c.endpoint.port), portText: c.endpoint.portAndProtocol, sent: c.bytesSent, received: c.bytesReceived,
            lastSeen: c.lastSeen, isLive: c.isLive, isIncoming: c.direction == .incoming, childCount: 0, connection: c)
    }
}
