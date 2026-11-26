import SwiftUI
import EgronCore

// Projection, viewport and hit-testing for the Map screen. Pure value math with no view or model dependencies,
// so it can be tested on its own. Everything is drawn from `WorldMap` (offline Natural Earth outlines).

/// Equirectangular projection into "base space": x = longitude + 180 (0...360), y = 84 - latitude. The visible
/// band is 84°N to 58°S (Antarctica is cropped), so the world is 360 x 142 base units, like the design's viewBox.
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

/// Pan and zoom state. `center` is the base-space point shown in the middle of the view.
nonisolated struct MapViewport: Equatable, Sendable {
    static let minZoom: CGFloat = 1
    static let maxZoom: CGFloat = 40

    var zoom: CGFloat = 1
    var center: CGPoint = MapProjection.center

    /// Points per base unit at zoom 1: the whole world fits the view.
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

    /// The transform that maps base space to view points (for drawing paths without re-projecting them).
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

    /// Multiplies the zoom, keeping the base-space point under `anchor` (view points) where it is.
    func zoomed(by factor: CGFloat, about anchor: CGPoint, in size: CGSize) -> MapViewport {
        let anchorBase = toBase(anchor, in: size)
        var v = self
        v.zoom = min(max(zoom * factor, Self.minZoom), Self.maxZoom)
        let s = v.scale(in: size)
        guard s > 0 else { return self }
        v.center = CGPoint(x: anchorBase.x - (anchor.x - size.width / 2) / s, y: anchorBase.y - (anchor.y - size.height / 2) / s)
        return v.clamped(in: size)
    }

    /// Moves the content with the pointer by `delta` view points.
    func panned(by delta: CGSize, in size: CGSize) -> MapViewport {
        let s = scale(in: size)
        guard s > 0 else { return self }
        var v = self
        v.center = CGPoint(x: center.x - delta.width / s, y: center.y - delta.height / s)
        return v.clamped(in: size)
    }

    /// Recentres on a base-space point when it is outside the middle of the view (used when the list selects a country).
    func revealing(_ base: CGPoint, in size: CGSize, margin: CGFloat = 40) -> MapViewport {
        let p = toScreen(base, in: size)
        let inside = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin).contains(p)
        guard !inside else { return self }
        var v = self
        v.center = base
        return v.clamped(in: size)
    }
}

/// One country prepared for drawing and hit-testing, in base space.
nonisolated struct MapCountryGeometry: Identifiable {
    let code: String
    let name: String
    let path: Path
    let rings: [[CGPoint]]
    let bounds: CGRect
    /// Area of the largest ring in base units squared: used to draw big countries first and to prefer
    /// the small one when outlines overlap (enclaves such as Lesotho inside South Africa).
    let area: CGFloat
    let labelPoint: CGPoint?
    var id: String { code }

    /// Even-odd point-in-polygon against every ring, after a cheap bounding-box test.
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

/// All countries of a `WorldMap`, projected once. Rebuilt only when the map data changes, never per frame or per zoom.
nonisolated struct MapGeometry {
    /// Largest first, so smaller countries are drawn (and hit) on top of any surrounding one.
    let countries: [MapCountryGeometry]
    let byCode: [String: Int]
    /// Every outline merged, for one fill and one hairline stroke of all land.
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

    /// The code of the smallest country outline containing a base-space point.
    func countryCode(at base: CGPoint) -> String? {
        var best: MapCountryGeometry?
        for c in countries where c.contains(base) {
            if best == nil || c.area <= best!.area { best = c }
        }
        return best?.code
    }
}

/// Caches the projected geometry for the current `WorldMap`, so a view body never re-projects it.
/// A reference type on purpose: reading it from `body` must not mutate observable state.
final class MapGeometryCache {
    private var key: [String] = []
    private var cached = MapGeometry.empty

    func geometry(for map: WorldMap) -> MapGeometry {
        let k = [String(map.countries.count), map.countries.first?.code ?? "", map.countries.last?.code ?? "",
                 String(map.countries.reduce(0) { $0 + $1.rings.count })]
        if k != key { cached = MapGeometry(map); key = k }
        return cached
    }
}

/// Which element of the map the pointer is over.
nonisolated enum MapHit: Equatable {
    case pin(id: String, countryCode: String)
    case country(code: String)

    var countryCode: String {
        switch self { case .pin(_, let c): c; case .country(let c): c }
    }
}

/// A pin ready to draw: projected once per data change, sized by connection count.
nonisolated struct MapPinMark: Identifiable, Equatable {
    let id: String
    let countryCode: String
    let base: CGPoint
    let connections: Int
    let isDenied: Bool

    /// Pin diameter in points, 12...42 growing with the square root of the connection count (the design's formula).
    static func diameter(connections: Int, maximum: Int) -> CGFloat {
        guard maximum > 0 else { return 12 }
        return (12 + (Double(connections) / Double(maximum)).squareRoot() * 30).rounded()
    }

    /// "1.2k" above a thousand, otherwise the number.
    static func label(for n: Int) -> String {
        n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : String(n)
    }
}

nonisolated enum MapHitTesting {
    /// Pins win over countries (a pin sits on top). Among overlapping pins the nearest centre wins (ties go to the
    /// later, smaller pin, which is drawn on top). Screen-space radius, so zoom does not matter.
    static func hit(at point: CGPoint, in size: CGSize, viewport: MapViewport, pins: [MapPinMark], geometry: MapGeometry,
                    maximumConnections: Int, slop: CGFloat = 2) -> MapHit? {
        var best: (mark: MapPinMark, distance: CGFloat)?
        for mark in pins {
            let c = viewport.toScreen(mark.base, in: size)
            let r = MapPinMark.diameter(connections: mark.connections, maximum: maximumConnections) / 2 + slop
            let d = hypot(c.x - point.x, c.y - point.y)
            guard d <= r else { continue }
            if best == nil || d <= best!.distance { best = (mark, d) }
        }
        if let best { return .pin(id: best.mark.id, countryCode: best.mark.countryCode) }
        let base = viewport.toBase(point, in: size)
        return geometry.countryCode(at: base).map { .country(code: $0) }
    }
}

/// Curve from the user's Mac to a pin, bowed upwards like the design's arcs.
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
