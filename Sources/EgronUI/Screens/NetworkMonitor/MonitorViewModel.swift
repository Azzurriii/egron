import SwiftUI
import Observation
import EgronCore

/// Derived state of the Network Monitor: groups, sorts and filters the model's flows once per model change
/// instead of inside `body`. Grouping, filters and expansion live in `AppModel` so they survive leaving the screen.
@MainActor @Observable
final class MonitorViewModel {
    // MARK: - User-controlled state
    var sortOrder: [KeyPathComparator<MonitorRow>]
    var selectedGroupID: String?
    /// True while the pointer is over the list or the inspector. Rows then keep their place: values still update
    /// every second, but nothing is re-sorted and new rows are added at the end. The list is sorted again shortly
    /// after the pointer leaves both, and at once when the sort order, grouping, range, filters or search change.
    private(set) var holdsRowOrder = false
    /// Delay before rows are re-sorted after the pointer leaves; long enough to reach the inspector or a context menu.
    @ObservationIgnored var holdReleaseDelay: Duration = .milliseconds(600)
    var appDecision: AppDecisionRequest?

    // MARK: - Derived state
    private(set) var groups: [MonitorRow] = []
    private(set) var rowsByID: [String: MonitorRow] = [:]
    private(set) var emptyReason: MonitorEmptyReason?
    private(set) var hasLoaded = false
    private(set) var now = Date()
    private var tick = 0
    @ObservationIgnored private var inRangeCount = 0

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
    /// The base domain of each host seen, so grouping by domain does not work it out again for every row each second.
    @ObservationIgnored private var baseDomains: [String: String] = [:]

    init() {
        sortOrder = Self.defaultSortOrder
    }

    static let defaultSortOrder = [KeyPathComparator(\MonitorRow.lastSeen, order: .reverse)]

    var firstColumnTitle: String {
        switch model?.monitorGrouping ?? .apps {
        case .apps: "Application / Server"
        case .domains: "Domain / Server"
        case .countries: "Country / Server"
        }
    }

    // MARK: - Lifecycle

    func start(model: AppModel) {
        stop()
        self.model = model
        generation += 1
        track()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self else { return }
                self.updateTime()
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

    enum HoverRegion { case list, inspector }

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

    /// The clock only changes relative times until a flow crosses the trailing range boundary.
    func updateTime() {
        guard let model else { return }
        let current = model.clock()
        if model.timeSelection == nil,
           model.connectionsSince(current.addingTimeInterval(-model.monitorRange.duration)).count != inRangeCount {
            tick &+= 1
        } else {
            now = current
        }
    }

    /// Rebuilds now instead of after the next model change. For tests.
    func refresh() {
        generation += 1
        track()
    }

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

    // MARK: - Actions

    /// A hidden column must not keep ordering the rows.
    func stopSorting(by keyPath: PartialKeyPath<MonitorRow>) {
        guard sortOrder.contains(where: { $0.keyPath == keyPath }) else { return }
        sortOrder.removeAll { $0.keyPath == keyPath }
        if sortOrder.isEmpty { sortOrder = Self.defaultSortOrder }
    }

    func isExpanded(_ id: String) -> Bool { model?.monitorExpanded.contains(id) ?? false }

    func setExpanded(_ id: String, _ value: Bool) {
        if value { model?.monitorExpanded.insert(id) } else { model?.monitorExpanded.remove(id) }
    }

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

    // MARK: - Derivation

    private struct RebuildPass { var term: String }

    private func rebuild(_ model: AppModel) -> RebuildPass {
        _ = tick
        let now = model.clock()
        let range = model.monitorRange
        let grouping = model.settings.showLocations || model.monitorGrouping != .countries ? model.monitorGrouping : .apps
        let filters = model.monitorFilter
        let sortOrder = self.sortOrder
        let query = model.currentConnectionQuery()
        let term = query.text
        let context = model.searchContext(for: query)
        let selection = model.timeSelection
        let hold = holdsRowOrder
        let inRange = selection.map { model.connections(activeIn: $0)[...] } ?? model.connectionsSince(now.addingTimeInterval(-range.duration))
        inRangeCount = inRange.count
        let searched = query.isEmpty ? inRange : inRange.filter { query.matches($0, in: context) }[...]
        let visible = filters.isActive ? searched.filter(filters.accepts)[...] : searched

        let reason: MonitorEmptyReason?
        if model.connections.isEmpty { reason = .noConnections }
        else if inRange.isEmpty { reason = selection == nil ? .outOfRange(range) : .noneInSelection }
        else if searched.isEmpty { reason = .noSearchResults(term) }
        else if visible.isEmpty { reason = .filtered }
        else { reason = nil }

        if baseDomains.count > 50_000 { baseDomains.removeAll(keepingCapacity: true) }
        var built = Self.makeGroups(from: visible, grouping: grouping, sortOrder: sortOrder, baseDomains: &baseDomains)
        let basis = ShownOrder.Basis(grouping: grouping, range: range, selection: selection, filters: filters, term: term,
                                     sortOrder: sortOrder)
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

    private static func makeGroups(from list: ArraySlice<Connection>, grouping: ConnectionGrouping, sortOrder: [KeyPathComparator<MonitorRow>],
                                   baseDomains: inout [String: String]) -> [MonitorRow] {
        func key(_ c: Connection) -> String {
            switch grouping {
            case .apps: return c.app.id
            case .domains:
                let host = c.endpoint.displayHost
                if let known = baseDomains[host] { return known }
                let base = DomainName.baseDomain(of: host)
                baseDomains[host] = base
                return base
            case .countries: return c.endpoint.geo?.countryCode ?? "??"
            }
        }
        var buckets: [String: [Connection]] = [:]
        for c in list { buckets[key(c), default: []].append(c) }

        // Filtering and bucketing preserve AppModel's newest-first order, including the id tie-break.
        let needsServerSort = sortOrder != defaultSortOrder
        let groups = buckets.map { k, cs -> MonitorRow in
            let first = cs[0]
            let title: String
            switch grouping {
            case .apps: title = first.app.name
            case .domains: title = k
            case .countries: title = first.endpoint.geo?.country ?? "Unknown Location"
            }
            let location = GroupLocation.text(for: cs, groupedByCountry: grouping == .countries)
            let denied = cs.filter(\.isDenied).count
            let servers = cs.map { serverRow($0, grouping: grouping) }
            return MonitorRow(
                id: "\(grouping.rawValue):\(k)", kind: .group, grouping: grouping, title: title, subtitle: nil,
                app: grouping == .apps ? first.app : nil, countryCode: grouping == .countries ? k : nil,
                verdict: denied == 0 ? .allowed : (denied == cs.count ? .denied : .mixed), location: location,
                interface: Set(cs.map(\.interface.displayName)).count == 1 ? first.interface.displayName : "Multiple",
                port: 0, portText: "", sent: cs.reduce(0) { $0 + $1.bytesSent }, received: cs.reduce(0) { $0 + $1.bytesReceived },
                lastSeen: first.lastSeen, isLive: cs.contains { $0.isLive }, isIncoming: false,
                childCount: cs.count, servers: needsServerSort ? MonitorRowOrder.sorted(servers, using: sortOrder) : servers, connection: nil)
        }
        return MonitorRowOrder.sorted(groups, using: sortOrder)
    }

    private static func serverRow(_ c: Connection, grouping: ConnectionGrouping) -> MonitorRow {
        let geo = c.endpoint.geo
        return MonitorRow(
            id: c.id, kind: .server, grouping: grouping, title: c.endpoint.displayHost,
            subtitle: grouping == .apps ? nil : c.app.name, app: c.app, countryCode: geo?.countryCode,
            verdict: c.isDenied ? .denied : .allowed,
            location: geo.map { $0.isLocal ? "Local network" : $0.shortName } ?? "Unknown",
            interface: c.interface.displayName,
            port: Int(c.endpoint.port), portText: c.endpoint.portAndProtocol, sent: c.bytesSent, received: c.bytesReceived,
            lastSeen: c.lastSeen, isLive: c.isLive, isIncoming: c.direction == .incoming, childCount: 0, connection: c)
    }
}

/// Sorts rows as the table's sort order says, with the row id as the last word so the order is always the same.
///
/// The whole list is sorted again every second, so this avoids what made `sorted(using:)` slow here: it reads each
/// column into a plain array once and sorts positions by those values, instead of reading key paths and moving
/// whole rows (which are large) on every comparison. Equal values are settled by comparing ids as plain text, not
/// by the rules of the user's language.
nonisolated enum MonitorRowOrder {
    private typealias Step = (Int, Int) -> ComparisonResult

    static func sorted(_ rows: [MonitorRow], using sortOrder: [KeyPathComparator<MonitorRow>]) -> [MonitorRow] {
        guard rows.count > 1 else { return rows }
        let steps = sortOrder.compactMap { step($0, rows) }
        // A column this does not know: sort as before.
        guard steps.count == sortOrder.count else { return rows.sorted(using: sortOrder + [KeyPathComparator(\MonitorRow.id)]) }
        let ids = rows.map(\.id)
        let order = rows.indices.sorted { i, j in
            for step in steps {
                let result = step(i, j)
                if result != .orderedSame { return result == .orderedAscending }
            }
            return ids[i] < ids[j]
        }
        return order.map { rows[$0] }
    }

    private static func step(_ comparator: KeyPathComparator<MonitorRow>, _ rows: [MonitorRow]) -> Step? {
        let forward = comparator.order == .forward
        func by<Value: Comparable>(_ value: (MonitorRow) -> Value) -> Step {
            let values = rows.map(value)
            return { i, j in
                let x = values[i], y = values[j]
                if x == y { return .orderedSame }
                return (x < y) == forward ? .orderedAscending : .orderedDescending
            }
        }
        // Text sorts the way the Finder sorts names, as the column's own comparator does.
        func text(_ value: (MonitorRow) -> String) -> Step {
            let values = rows.map(value)
            return { i, j in
                let result = values[i].localizedStandardCompare(values[j])
                if forward || result == .orderedSame { return result }
                return result == .orderedAscending ? .orderedDescending : .orderedAscending
            }
        }
        let keyPath = comparator.keyPath
        if keyPath == \MonitorRow.lastSeen { return by { $0.lastSeen } }
        if keyPath == \MonitorRow.sent { return by { $0.sent } }
        if keyPath == \MonitorRow.received { return by { $0.received } }
        if keyPath == \MonitorRow.port { return by { $0.port } }
        if keyPath == \MonitorRow.ruleRank { return by { $0.ruleRank } }
        if keyPath == \MonitorRow.title { return text { $0.title } }
        if keyPath == \MonitorRow.location { return text { $0.location } }
        if keyPath == \MonitorRow.interface { return text { $0.interface } }
        return nil
    }
}

private struct ShownOrder {
    struct Basis: Equatable {
        var grouping: ConnectionGrouping
        var range: TrafficRange
        var selection: ClosedRange<Date>?
        var filters: MonitorFilter
        var term: String
        var sortOrder: [KeyPathComparator<MonitorRow>]
    }

    var basis: Basis?
    /// The rows as shown. Their positions are worked out only when rows are held, not on every rebuild.
    private var rows: [MonitorRow] = []

    init() {}

    init(basis: Basis, rows: [MonitorRow]) {
        self.basis = basis
        self.rows = rows
    }

    func applied(to sorted: [MonitorRow]) -> [MonitorRow] {
        let shown = Dictionary(rows.map { ($0.id, $0.servers) }, uniquingKeysWith: { first, _ in first })
        return Self.held(sorted, positions: Self.positions(of: rows)).map { g in
            guard let servers = shown[g.id] else { return g }
            var g = g
            g.servers = Self.held(g.servers, positions: Self.positions(of: servers))
            return g
        }
    }

    private static func positions(of rows: [MonitorRow]) -> [String: Int] {
        var positions: [String: Int] = [:]
        positions.reserveCapacity(rows.count)
        for (i, row) in rows.enumerated() { positions[row.id] = i }
        return positions
    }

    private static func held(_ rows: [MonitorRow], positions: [String: Int]) -> [MonitorRow] {
        var known: [(position: Int, index: Int)] = []
        var added: [Int] = []
        for i in rows.indices {
            if let position = positions[rows[i].id] { known.append((position, i)) } else { added.append(i) }
        }
        known.sort { $0.position < $1.position }
        return known.map { rows[$0.index] } + added.map { rows[$0] }
    }
}
