import SwiftUI
import EgronCore

/// Equirectangular projection into "base space": x = longitude + 180 (0...360), y = 84 - latitude. The visible
/// band is 84°N to 58°S (Antarctica is cropped), so the world is 360 x 142 base units.
nonisolated enum MapProjection {
    static let width: CGFloat = 360
    static let height: CGFloat = 142
    static let topLatitude: Double = 84
    static let bottomLatitude: Double = -58

    static func isValid(latitude: Double, longitude: Double) -> Bool {
        latitude.isFinite && longitude.isFinite && abs(latitude) <= 90 && abs(longitude) <= 180 && !(latitude == 0 && longitude == 0)
    }

    /// Base-space point, or `nil` when a coordinate is NaN or out of range (a pin must never be drawn there).
    static func project(latitude: Double, longitude: Double) -> CGPoint? {
        guard isValid(latitude: latitude, longitude: longitude) else { return nil }
        return CGPoint(x: longitude + 180, y: topLatitude - latitude)
    }

    static func project(_ p: GeoPoint) -> CGPoint? { project(latitude: p.latitude, longitude: p.longitude) }

    static func unproject(_ p: CGPoint) -> GeoPoint {
        GeoPoint(longitude: Double(p.x) - 180, latitude: topLatitude - Double(p.y))
    }

    static let center = CGPoint(x: width / 2, y: height / 2)
}

nonisolated struct MapViewport: Equatable, Sendable {
    static let minZoom: CGFloat = 1
    /// Deep enough (about 1000 points per degree) that cities a few kilometres apart get markers of their own.
    static let maxZoom: CGFloat = 400

    var zoom: CGFloat = 1
    var center: CGPoint = MapProjection.center

    static func fitScale(in size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        return min(size.width / MapProjection.width, size.height / MapProjection.height)
    }

    func scale(in size: CGSize) -> CGFloat { Self.fitScale(in: size) * zoom }

    func toScreen(_ base: CGPoint, in size: CGSize) -> CGPoint {
        let s = scale(in: size)
        return CGPoint(x: (base.x - center.x) * s + size.width / 2, y: (base.y - center.y) * s + size.height / 2)
    }

    func toBase(_ screen: CGPoint, in size: CGSize) -> CGPoint {
        let s = scale(in: size)
        guard s > 0 else { return center }
        return CGPoint(x: (screen.x - size.width / 2) / s + center.x, y: (screen.y - size.height / 2) / s + center.y)
    }

    func transform(in size: CGSize) -> CGAffineTransform {
        let s = scale(in: size)
        return CGAffineTransform(a: s, b: 0, c: 0, d: s,
                                 tx: size.width / 2 - center.x * s, ty: size.height / 2 - center.y * s)
    }

    /// Keeps the map covering the view whenever it is larger than the view, and centred when it is smaller.
    func clamped(in size: CGSize) -> MapViewport {
        var v = self
        v.zoom = min(max(zoom, Self.minZoom), Self.maxZoom)
        let s = v.scale(in: size)
        guard s > 0 else { return v }
        func clampAxis(_ c: CGFloat, view: CGFloat, extent: CGFloat) -> CGFloat {
            let half = view / s / 2
            return half * 2 >= extent ? extent / 2 : min(max(c, half), extent - half)
        }
        v.center.x = clampAxis(v.center.x, view: size.width, extent: MapProjection.width)
        v.center.y = clampAxis(v.center.y, view: size.height, extent: MapProjection.height)
        return v
    }

    func zoomed(by factor: CGFloat, about anchor: CGPoint, in size: CGSize) -> MapViewport {
        let anchorBase = toBase(anchor, in: size)
        var v = self
        v.zoom = min(max(zoom * factor, Self.minZoom), Self.maxZoom)
        let s = v.scale(in: size)
        guard s > 0 else { return self }
        v.center = CGPoint(x: anchorBase.x - (anchor.x - size.width / 2) / s, y: anchorBase.y - (anchor.y - size.height / 2) / s)
        return v.clamped(in: size)
    }

    func panned(by delta: CGSize, in size: CGSize) -> MapViewport {
        let s = scale(in: size)
        guard s > 0 else { return self }
        var v = self
        v.center = CGPoint(x: center.x - delta.width / s, y: center.y - delta.height / s)
        return v.clamped(in: size)
    }

    /// The view that shows all of `rect` (base space) with `margin` points around it, zoomed in no further than
    /// `maxZoom` so a single place does not fill the screen.
    static func fitting(_ rect: CGRect, in size: CGSize, margin: CGFloat = 48, maxZoom: CGFloat = 12) -> MapViewport {
        guard !rect.isNull, size.width > 2 * margin, size.height > 2 * margin else { return MapViewport() }
        let fit = fitScale(in: size)
        guard fit > 0 else { return MapViewport() }
        let w = max(rect.width, 1e-6), h = max(rect.height, 1e-6)
        let scale = min((size.width - 2 * margin) / w, (size.height - 2 * margin) / h)
        var v = MapViewport()
        v.zoom = min(max(scale / fit, minZoom), min(maxZoom, Self.maxZoom))
        v.center = CGPoint(x: rect.midX, y: rect.midY)
        return v.clamped(in: size)
    }

    func revealing(_ base: CGPoint, in size: CGSize, margin: CGFloat = 40) -> MapViewport {
        let p = toScreen(base, in: size)
        let inside = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin).contains(p)
        guard !inside else { return self }
        var v = self
        v.center = base
        return v.clamped(in: size)
    }
}

nonisolated struct MapCountryGeometry: Identifiable {
    let code: String
    let name: String
    let path: Path
    let rings: [[CGPoint]]
    let bounds: CGRect
    /// Area of the largest ring: big countries are drawn first and small ones win hit tests (enclaves such as Lesotho).
    let area: CGFloat
    let labelPoint: CGPoint?
    var id: String { code }

    func contains(_ p: CGPoint) -> Bool {
        guard bounds.contains(p) else { return false }
        return rings.contains { Self.ring($0, contains: p) }
    }

    static func ring(_ ring: [CGPoint], contains p: CGPoint) -> Bool {
        var inside = false
        var j = ring.count - 1
        for i in ring.indices {
            let a = ring[i], b = ring[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }
}

nonisolated struct MapGeometry {
    /// Largest first, so smaller countries are drawn (and hit) on top of any surrounding one.
    let countries: [MapCountryGeometry]
    let byCode: [String: Int]
    let landPath: Path

    static let empty = MapGeometry(countries: [])

    init(countries: [MapCountryGeometry]) {
        let sorted = countries.sorted { $0.area != $1.area ? $0.area > $1.area : $0.code < $1.code }
        self.countries = sorted
        var index: [String: Int] = [:]
        for (i, c) in sorted.enumerated() where index[c.code] == nil { index[c.code] = i }
        byCode = index
        var land = Path()
        for c in sorted { land.addPath(c.path) }
        landPath = land
    }

    init(_ map: WorldMap) {
        self.init(countries: map.countries.compactMap(Self.geometry(for:)))
    }

    static func geometry(for shape: CountryShape) -> MapCountryGeometry? {
        var path = Path()
        var rings: [[CGPoint]] = []
        var bounds = CGRect.null
        var largest: CGFloat = 0
        for raw in shape.rings {
            let ring = raw.compactMap(MapProjection.project)
            guard ring.count >= 3 else { continue }
            path.move(to: ring[0])
            for p in ring.dropFirst() { path.addLine(to: p) }
            path.closeSubpath()
            let box = ring.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            bounds = bounds.union(box)
            largest = max(largest, box.width * box.height)
            rings.append(ring)
        }
        guard !rings.isEmpty, !bounds.isNull else { return nil }
        return MapCountryGeometry(code: shape.code, name: shape.name, path: path, rings: rings, bounds: bounds, area: largest,
                                  labelPoint: MapProjection.project(shape.labelPoint))
    }

    func country(code: String) -> MapCountryGeometry? { byCode[code.uppercased()].map { countries[$0] } }

    func countryCode(at base: CGPoint) -> String? {
        var best: MapCountryGeometry?
        for c in countries where c.contains(base) {
            if best == nil || c.area <= best!.area { best = c }
        }
        return best?.code
    }
}

/// A reference type on purpose: reading it from `body` must not mutate observable state.
final class MapGeometryCache {
    private var key: [String] = []
    private var cached = MapGeometry.empty
    private var detailKey: [String] = []
    private var detailCached: MapGeometry?

    func geometry(for map: WorldMap) -> MapGeometry {
        let k = Self.key(map)
        if k != key { cached = MapGeometry(map); key = k }
        return cached
    }

    /// The finer outlines drawn when zoomed in, or nil until they are loaded.
    func detail(for map: WorldMap?) -> MapGeometry? {
        guard let map, !map.isEmpty else { return nil }
        let k = Self.key(map)
        if k != detailKey { detailCached = MapGeometry(map); detailKey = k }
        return detailCached
    }

    private static func key(_ map: WorldMap) -> [String] {
        [String(map.countries.count), map.countries.first?.code ?? "", map.countries.last?.code ?? "",
         String(map.countries.reduce(0) { $0 + $1.rings.count })]
    }
}

nonisolated enum MapHit: Equatable {
    /// A place or a group of nearby places; `id` is a `MapCluster.id`, `countryCode` that of its largest place.
    case pin(id: String, countryCode: String)
    case country(code: String)

    var countryCode: String {
        switch self { case .pin(_, let c): c; case .country(let c): c }
    }
}

nonisolated struct MapPinMark: Identifiable, Equatable {
    let id: String
    let countryCode: String
    let base: CGPoint
    let connections: Int
    let isDenied: Bool
    var denied: Int = 0
    /// City name, or empty for a country-level place.
    var name: String = ""

    static func diameter(connections: Int, maximum: Int) -> CGFloat {
        guard maximum > 0 else { return 12 }
        return (12 + (Double(connections) / Double(maximum)).squareRoot() * 30).rounded()
    }

    static func label(for n: Int) -> String {
        n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : String(n)
    }
}

/// Places drawn as one marker because they would overlap at the current zoom. A lone place is a cluster of one.
nonisolated struct MapCluster: Identifiable, Equatable {
    /// The largest member's id when alone, so selection survives zooming; "group:" plus it otherwise.
    let id: String
    /// Members, largest first. The marker sits on the first.
    let members: [MapPinMark]
    let connections: Int
    let denied: Int

    init(members: [MapPinMark]) {
        self.members = members
        connections = members.reduce(0) { $0 + $1.connections }
        denied = members.reduce(0) { $0 + $1.denied }
        id = members.count == 1 ? members[0].id : "group:\(members[0].id)"
    }

    var leader: MapPinMark { members[0] }
    var base: CGPoint { leader.base }
    var isGroup: Bool { members.count > 1 }
    var isDenied: Bool { members.allSatisfy(\.isDenied) }
    var countryCode: String { leader.countryCode }
    /// Countries of the members, in member order, without repeats.
    var countryCodes: [String] {
        var seen = Set<String>()
        return members.map(\.countryCode).filter { seen.insert($0).inserted }
    }
    /// Base-space box around every member.
    var bounds: CGRect { members.reduce(CGRect.null) { $0.union(CGRect(origin: $1.base, size: .zero)) } }

    func contains(placeID: String?) -> Bool { placeID.map { id in members.contains { $0.id == id } } ?? false }
}

nonisolated enum MapClustering {
    /// Groups places closer than `radius` screen points at `scale` (points per base unit). Places are taken largest
    /// first (ties by id) and each joins the nearest existing marker within reach, else starts its own, so the result
    /// depends only on the zoom, never on the pan, and repeats exactly for the same input. Largest cluster first.
    static func cluster(_ marks: [MapPinMark], scale: CGFloat, radius: CGFloat = 24) -> [MapCluster] {
        guard scale > 0, !marks.isEmpty else { return [] }
        let reach = radius / scale
        let ordered = marks.sorted { $0.connections != $1.connections ? $0.connections > $1.connections : $0.id < $1.id }
        struct Cell: Hashable { var x: Int; var y: Int }
        func cell(_ p: CGPoint) -> Cell { Cell(x: Int((p.x / reach).rounded(.down)), y: Int((p.y / reach).rounded(.down))) }
        var groups: [[MapPinMark]] = []
        var grid: [Cell: [Int]] = [:]
        for mark in ordered {
            let home = cell(mark.base)
            var best: (index: Int, distance: CGFloat)?
            for dx in -1...1 {
                for dy in -1...1 {
                    for i in grid[Cell(x: home.x + dx, y: home.y + dy)] ?? [] {
                        let leader = groups[i][0].base
                        let d = hypot(leader.x - mark.base.x, leader.y - mark.base.y)
                        guard d <= reach else { continue }
                        if best == nil || d < best!.distance || (d == best!.distance && i < best!.index) { best = (i, d) }
                    }
                }
            }
            if let best {
                groups[best.index].append(mark)
            } else {
                grid[home, default: []].append(groups.count)
                groups.append([mark])
            }
        }
        return groups.map(MapCluster.init(members:))
            .sorted { $0.connections != $1.connections ? $0.connections > $1.connections : $0.id < $1.id }
    }
}

nonisolated enum MapHitTesting {
    /// Markers win over countries (a marker sits on top). Among overlapping markers the nearest centre wins (ties go
    /// to the later, smaller one, which is drawn on top). Screen-space radius, so zoom does not matter.
    static func hit(at point: CGPoint, in size: CGSize, viewport: MapViewport, clusters: [MapCluster], geometry: MapGeometry,
                    maximumConnections: Int, slop: CGFloat = 2) -> MapHit? {
        var best: (cluster: MapCluster, distance: CGFloat)?
        for cluster in clusters {
            let c = viewport.toScreen(cluster.base, in: size)
            let r = MapPinMark.diameter(connections: cluster.connections, maximum: maximumConnections) / 2 + slop
            let d = hypot(c.x - point.x, c.y - point.y)
            guard d <= r else { continue }
            if best == nil || d <= best!.distance { best = (cluster, d) }
        }
        if let best { return .pin(id: best.cluster.id, countryCode: best.cluster.countryCode) }
        let base = viewport.toBase(point, in: size)
        return geometry.countryCode(at: base).map { .country(code: $0) }
    }

    /// Pins as clusters of one, for callers that do not group.
    static func hit(at point: CGPoint, in size: CGSize, viewport: MapViewport, pins: [MapPinMark], geometry: MapGeometry,
                    maximumConnections: Int, slop: CGFloat = 2) -> MapHit? {
        hit(at: point, in: size, viewport: viewport, clusters: pins.map { MapCluster(members: [$0]) }, geometry: geometry,
            maximumConnections: maximumConnections, slop: slop)
    }
}

nonisolated enum MapArc {
    static func control(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let dist = hypot(b.x - a.x, b.y - a.y)
        return CGPoint(x: mid.x, y: mid.y - dist * 0.3)
    }
}

/// Flag emoji for an ISO 3166 alpha-2 code. Anything else (three-letter territory codes, "LAN") gets no flag.
nonisolated enum CountryFlag {
    static func emoji(for code: String) -> String? {
        let scalars = code.uppercased().unicodeScalars
        guard scalars.count == 2, scalars.allSatisfy({ $0.value >= 0x41 && $0.value <= 0x5A }) else { return nil }
        var out = ""
        for s in scalars { if let r = Unicode.Scalar(0x1F1E6 + s.value - 0x41) { out.unicodeScalars.append(r) } }
        return out
    }
}
