import Foundation

/// In-memory, bucketed traffic aggregates. Reads are synchronous (so UI can read them in `body`); the `Store`
/// persists dirty rows. Four resolutions are kept: 10 s (1 h), 1 min (3 days), 1 h (90 days), 1 day (3 years).
public struct TrafficLedger: Sendable {
    public struct Cell: Sendable, Hashable {
        public var bytesIn: UInt64 = 0
        public var bytesOut: UInt64 = 0
        public var connections: Int = 0
        public var denied: Int = 0
        public init(bytesIn: UInt64 = 0, bytesOut: UInt64 = 0, connections: Int = 0, denied: Int = 0) {
            self.bytesIn = bytesIn; self.bytesOut = bytesOut; self.connections = connections; self.denied = denied
        }
        mutating func add(_ o: Cell) {
            bytesIn &+= o.bytesIn; bytesOut &+= o.bytesOut; connections += o.connections; denied += o.denied
        }
    }

    public struct Row: Sendable, Hashable {
        public var resolution: TrafficResolution
        public var bucketStart: Int
        public var appID: String
        public var cell: Cell
        public init(resolution: TrafficResolution, bucketStart: Int, appID: String, cell: Cell) {
            self.resolution = resolution; self.bucketStart = bucketStart; self.appID = appID; self.cell = cell
        }
    }

    struct DirtyKey: Hashable { var resolution: TrafficResolution; var start: Int; var appID: String }

    private var tables: [TrafficResolution: [Int: [String: Cell]]] = [:]
    private var dirty: Set<DirtyKey> = []
    public private(set) var apps: [String: AppIdentity] = [:]

    public init() {}

    public static let retention: [TrafficResolution: TimeInterval] = [
        .tenSeconds: 3600, .minute: 3 * 86_400, .hour: 90 * 86_400, .day: 3 * 365 * 86_400,
    ]

    public static func bucketStart(_ date: Date, _ res: TrafficResolution, calendar: Calendar = .current) -> Int {
        if res == .day { return Int(calendar.startOfDay(for: date).timeIntervalSince1970) }
        let step = Double(res.rawValue)
        return Int((date.timeIntervalSince1970 / step).rounded(.down) * step)
    }

    public mutating func record(app: AppIdentity, at date: Date, bytesIn: UInt64 = 0, bytesOut: UInt64 = 0,
                                connections: Int = 0, denied: Int = 0, calendar: Calendar = .current) {
        apps[app.id] = app
        let cell = Cell(bytesIn: bytesIn, bytesOut: bytesOut, connections: connections, denied: denied)
        for res in TrafficResolution.allCases {
            add(cell, res: res, start: Self.bucketStart(date, res, calendar: calendar), appID: app.id)
        }
    }

    public mutating func add(_ cell: Cell, res: TrafficResolution, start: Int, appID: String, markDirty: Bool = true) {
        tables[res, default: [:]][start, default: [:]][appID, default: Cell()].add(cell)
        if markDirty { dirty.insert(DirtyKey(resolution: res, start: start, appID: appID)) }
    }

    public mutating func registerApp(_ app: AppIdentity) { apps[app.id] = app }

    /// Loads persisted rows (not marked dirty).
    public mutating func load(rows: [Row]) {
        for r in rows { add(r.cell, res: r.resolution, start: r.bucketStart, appID: r.appID, markDirty: false) }
    }

    /// Rows changed since the last call; the caller persists them.
    public mutating func takeDirty() -> [Row] {
        let keys = dirty
        dirty.removeAll()
        return keys.compactMap { k in
            tables[k.resolution]?[k.start]?[k.appID].map { Row(resolution: k.resolution, bucketStart: k.start, appID: k.appID, cell: $0) }
        }
    }

    public var hasDirtyRows: Bool { !dirty.isEmpty }

    public var allRows: [Row] {
        tables.flatMap { res, byStart in
            byStart.flatMap { start, byApp in byApp.map { Row(resolution: res, bucketStart: start, appID: $0.key, cell: $0.value) } }
        }
    }

    public mutating func removeAll() { tables.removeAll(); dirty.removeAll() }

    /// Drops buckets older than the retention of each resolution. Returns the cutoffs so the store can prune too.
    @discardableResult
    public mutating func prune(now: Date) -> [TrafficResolution: Int] {
        var cutoffs: [TrafficResolution: Int] = [:]
        for (res, keep) in Self.retention {
            let cutoff = Int(now.timeIntervalSince1970 - keep)
            cutoffs[res] = cutoff
            tables[res] = tables[res]?.filter { $0.key >= cutoff }
        }
        dirty = dirty.filter { $0.start >= (cutoffs[$0.resolution] ?? .min) }
        return cutoffs
    }

    /// Continuous series (zero-filled) for a range, oldest first, optionally for one application.
    public func series(_ range: TrafficRange, appID: String? = nil, now: Date = Date(), calendar: Calendar = .current) -> [TrafficSample] {
        let table = tables[range.resolution] ?? [:]
        func cell(_ start: Int) -> Cell {
            guard let byApp = table[start] else { return Cell() }
            if let appID { return byApp[appID] ?? Cell() }
            return byApp.values.reduce(into: Cell()) { $0.add($1) }
        }
        func sample(_ start: Int, _ c: Cell) -> TrafficSample {
            TrafficSample(bucketStart: Date(timeIntervalSince1970: TimeInterval(start)), bytesIn: c.bytesIn, bytesOut: c.bytesOut,
                          connections: c.connections, denied: c.denied)
        }
        /// Adds up the days that fall in each interval, given the interval starts. A day belongs to the interval its
        /// middle is in: days start at local midnight, which moves by hours when the time zone changes.
        func summed(_ starts: [Date]) -> [TrafficSample] {
            var sums = [Cell](repeating: Cell(), count: starts.count)
            for start in table.keys {
                let middle = Date(timeIntervalSince1970: TimeInterval(start) + Self.halfDay)
                guard middle >= starts[0], let i = starts.lastIndex(where: { $0 <= middle }) else { continue }
                sums[i].add(cell(start))
            }
            return zip(starts, sums).map { sample(Int($0.timeIntervalSince1970), $1) }
        }
        let starts = bucketStarts(range, now: now, calendar: calendar)
        if range.resolution == .day { return summed(starts) }
        return starts.map { date in
            let start = Int(date.timeIntervalSince1970)
            return sample(start, cell(start))
        }
    }

    public func totals(_ range: TrafficRange, appID: String? = nil, now: Date = Date(), calendar: Calendar = .current) -> TrafficTotals {
        series(range, appID: appID, now: now, calendar: calendar).reduce(into: TrafficTotals()) {
            $0.bytesIn &+= $1.bytesIn; $0.bytesOut &+= $1.bytesOut; $0.connections += $1.connections; $0.denied += $1.denied
        }
    }

    public func topApps(_ range: TrafficRange, limit: Int = 6, now: Date = Date(), calendar: Calendar = .current) -> [AppTraffic] {
        let table = tables[range.resolution] ?? [:]
        let starts = bucketStarts(range, now: now, calendar: calendar)
        let first = Int(starts[0].timeIntervalSince1970 - (range.resolution == .day ? Self.halfDay : 0))
        var perApp: [String: Cell] = [:]
        for (start, byApp) in table where start >= first {
            for (id, c) in byApp { perApp[id, default: Cell()].add(c) }
        }
        return perApp
            .compactMap { id, c -> AppTraffic? in
                guard let app = apps[id], c.bytesIn + c.bytesOut > 0 else { return nil }
                return AppTraffic(app: app, bytesIn: c.bytesIn, bytesOut: c.bytesOut)
            }
            .sorted { $0.total != $1.total ? $0.total > $1.total : $0.app.name < $1.app.name }
            .prefix(limit).map { $0 }
    }

    private static let halfDay: TimeInterval = 43_200

    /// Share the interval boundaries without aggregating every application's traffic twice in topApps.
    private func bucketStarts(_ range: TrafficRange, now: Date, calendar: Calendar) -> [Date] {
        switch range {
        case .m5, .m15, .h1, .h24:
            let step = range.resolution.rawValue
            let count = Int(range.duration) / step
            let end = Self.bucketStart(now, range.resolution, calendar: calendar)
            return (0..<count).reversed().map { Date(timeIntervalSince1970: TimeInterval(end - $0 * step)) }
        case .d7, .d30, .m12:
            let component: Calendar.Component = range == .m12 ? .month : .day
            let count = range == .m12 ? 12 : (range == .d7 ? 7 : 30)
            let end = calendar.dateInterval(of: component, for: now)?.start ?? now
            return (0..<count).reversed().map { calendar.date(byAdding: component, value: -$0, to: end) ?? end }
        }
    }
}
