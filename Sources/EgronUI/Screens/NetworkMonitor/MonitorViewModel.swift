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
    /// True while the pointer is over the list or the inspector. Rows then keep their place: values still update
    /// every second, but nothing is re-sorted and new rows are added at the end. The list is sorted again shortly
    /// after the pointer leaves both, and at once when the sort order, grouping, range, filters or search change.
    private(set) var holdsRowOrder = false
    /// How long after the pointer left the rows are sorted again. Long enough to cross from the list to the
    /// inspector, or over the gap to a context menu, without the rows moving on the way.
    @ObservationIgnored var holdReleaseDelay: Duration = .milliseconds(600)
    /// The "Allow All" / "Deny All" confirmation for an application group, when one is being asked.
    var appDecision: AppDecisionRequest?

    // MARK: Derived state
    private(set) var groups: [MonitorRow] = []
    private(set) var rowsByID: [String: MonitorRow] = [:]
    private(set) var emptyReason: MonitorEmptyReason?
    private(set) var hasLoaded = false
    private(set) var now = Date()
    private var tick = 0

    @ObservationIgnored private var model: AppModel?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var lastSearch = ""
    @ObservationIgnored private var pendingReveal: String?
    @ObservationIgnored private var hoveredRegions: Set<HoverRegion> = []
    @ObservationIgnored private var holdRelease: Task<Void, Never>?
    /// The order the rows were last shown in and what it was built for. Not observed: `rebuild` reads and writes
    /// it, and must not depend on its own output.
    @ObservationIgnored private var shownOrder = ShownOrder()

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
        holdRelease?.cancel(); holdRelease = nil
        hoveredRegions.removeAll()
        holdsRowOrder = false
    }

    /// The parts of the screen that keep the rows in place while the pointer is over them.
    enum HoverRegion { case list, inspector }

    /// Reports the pointer entering or leaving a region (`onHover`).
    func pointer(_ inside: Bool, over region: HoverRegion) {
        if inside { hoveredRegions.insert(region) } else { hoveredRegions.remove(region) }
        holdRelease?.cancel(); holdRelease = nil
        if !hoveredRegions.isEmpty {
            if !holdsRowOrder { holdsRowOrder = true }
        } else if holdsRowOrder {
            let delay = holdReleaseDelay
            holdRelease = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, self.hoveredRegions.isEmpty else { return }
                self.holdsRowOrder = false
            }
        }
    }

    /// Rebuilds now instead of after the next model change. For tests.
    func refresh() {
        generation += 1
        track()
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
        let hold = holdsRowOrder
        // Only the flows in range are touched: they are the head of the model's list.
        let inRange = model.connectionsSince(now.addingTimeInterval(-range.duration))
        let searched = term.isEmpty ? inRange : inRange.filter(model.matchesSearch)[...]
        let visible = filters.isActive ? searched.filter(filters.accepts)[...] : searched

        let reason: MonitorEmptyReason?
        if model.connections.isEmpty { reason = .noConnections }
        else if inRange.isEmpty { reason = .outOfRange(range) }
        else if searched.isEmpty { reason = .noSearchResults(term) }
        else if visible.isEmpty { reason = .filtered }
        else { reason = nil }

        var built = Self.makeGroups(from: visible, grouping: grouping, sortOrder: sortOrder)
        let basis = ShownOrder.Basis(grouping: grouping, range: range, filters: filters, term: term, sortOrder: sortOrder)
        if hold, shownOrder.basis == basis { built = shownOrder.applied(to: built) }
        shownOrder = ShownOrder(basis: basis, rows: built)
        var rows: [String: MonitorRow] = [:]
        for g in built { rows[g.id] = g; for s in g.servers { rows[s.id] = s } }

        self.now = now
        self.groups = built
        self.rowsByID = rows
        self.emptyReason = reason
        self.hasLoaded = true
        return RebuildPass(term: term)
    }

    private static func makeGroups(from list: ArraySlice<Connection>, grouping: ConnectionGrouping, sortOrder: [KeyPathComparator<MonitorRow>]) -> [MonitorRow] {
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

/// The order the monitor's rows were last shown in, so it can be kept while the pointer is over the list.
private struct ShownOrder {
    /// Everything the order was built for. When any of it changes the rows are sorted afresh.
    struct Basis: Equatable {
        var grouping: ConnectionGrouping
        var range: TrafficRange
        var filters: MonitorFilter
        var term: String
        var sortOrder: [KeyPathComparator<MonitorRow>]
    }

    var basis: Basis?
    private var groups: [String: Int] = [:]
    private var servers: [String: [String: Int]] = [:]

    init() {}

    init(basis: Basis, rows: [MonitorRow]) {
        self.basis = basis
        for (i, g) in rows.enumerated() {
            groups[g.id] = i
            var positions: [String: Int] = [:]
            for (j, s) in g.servers.enumerated() { positions[s.id] = j }
            servers[g.id] = positions
        }
    }

    /// `sorted` with the rows that were already shown in their earlier places and the new ones after them (in
    /// their sorted order), for groups and for the servers inside each group.
    func applied(to sorted: [MonitorRow]) -> [MonitorRow] {
        Self.held(sorted, positions: groups).map { g in
            guard let positions = servers[g.id] else { return g }
            var g = g
            g.servers = Self.held(g.servers, positions: positions)
            return g
        }
    }

    private static func held(_ rows: [MonitorRow], positions: [String: Int]) -> [MonitorRow] {
        let known = rows.filter { positions[$0.id] != nil }.sorted { positions[$0.id]! < positions[$1.id]! }
        return known + rows.filter { positions[$0.id] == nil }
    }
}
