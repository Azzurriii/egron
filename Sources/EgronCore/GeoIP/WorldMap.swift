import Foundation

/// A point on the globe in degrees.
public struct GeoPoint: Sendable, Hashable, Codable {
    public var longitude: Double
    public var latitude: Double
    public init(longitude: Double, latitude: Double) { self.longitude = longitude; self.latitude = latitude }
}

/// One country outline from the bundled Natural Earth data set.
public struct CountryShape: Sendable, Identifiable, Hashable {
    /// ISO 3166 alpha-2 ("US"). Territories without a code use Natural Earth's three-letter `ADM0_A3`.
    public var code: String
    public var name: String
    public var continent: String
    /// Outer rings only, one per land mass. Holes (enclaves) are not drawn.
    public var rings: [[GeoPoint]]
    /// Where a label or pin for the whole country goes.
    public var labelPoint: GeoPoint
    public var id: String { code }
}

/// The offline world map: country outlines and label points read from a Natural Earth GeoJSON file
/// (public domain, naturalearthdata.com). Nothing is fetched; the file ships inside the app bundle.
public struct WorldMap: Sendable {
    public let countries: [CountryShape]
    private let byCode: [String: Int]

    public static let empty = WorldMap(countries: [])

    public init(countries: [CountryShape]) {
        self.countries = countries
        var index: [String: Int] = [:]
        for (i, c) in countries.enumerated() where index[c.code] == nil { index[c.code] = i }
        byCode = index
    }

    public var isEmpty: Bool { countries.isEmpty }

    public func country(code: String) -> CountryShape? { byCode[code.uppercased()].map { countries[$0] } }

    public enum LoadError: Error, Equatable { case notAFeatureCollection }

    /// Parses a GeoJSON `FeatureCollection` of `Polygon` / `MultiPolygon` features carrying Natural Earth
    /// properties (`ISO_A2_EH`, `NAME`, `CONTINENT`, `LABEL_X`, `LABEL_Y`). Features without geometry are skipped.
    public init(geoJSON data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = root["features"] as? [[String: Any]] else { throw LoadError.notAFeatureCollection }
        var out: [CountryShape] = []
        out.reserveCapacity(features.count)
        for feature in features {
            guard let props = feature["properties"] as? [String: Any],
                  let geometry = feature["geometry"] as? [String: Any],
                  let type = geometry["type"] as? String else { continue }
            let polygons: [[[[Double]]]]
            switch type {
            case "Polygon": polygons = (geometry["coordinates"] as? [[[Double]]]).map { [$0] } ?? []
            case "MultiPolygon": polygons = geometry["coordinates"] as? [[[[Double]]]] ?? []
            default: continue
            }
            let rings: [[GeoPoint]] = polygons.compactMap { polygon in
                guard let outer = polygon.first, outer.count >= 3 else { return nil }
                return outer.compactMap { $0.count >= 2 ? GeoPoint(longitude: $0[0], latitude: $0[1]) : nil }
            }
            guard !rings.isEmpty else { continue }
            func string(_ key: String) -> String? {
                guard let s = props[key] as? String, !s.isEmpty, s != "-99" else { return nil }
                return s
            }
            guard let code = string("ISO_A2_EH") ?? string("ISO_A2") ?? string("ADM0_A3") else { continue }
            let label: GeoPoint
            if let x = props["LABEL_X"] as? Double, let y = props["LABEL_Y"] as? Double {
                label = GeoPoint(longitude: x, latitude: y)
            } else {
                label = Self.centroid(of: rings.max { $0.count < $1.count } ?? rings[0])
            }
            out.append(CountryShape(code: code.uppercased(), name: string("NAME") ?? code, continent: string("CONTINENT") ?? "",
                                    rings: rings, labelPoint: label))
        }
        self.init(countries: out)
    }

    public init(url: URL) throws { try self.init(geoJSON: Data(contentsOf: url)) }

    /// Area-weighted centroid of a ring (planar approximation, good enough for a label point).
    static func centroid(of ring: [GeoPoint]) -> GeoPoint {
        var area = 0.0, cx = 0.0, cy = 0.0
        for i in ring.indices {
            let a = ring[i], b = ring[(i + 1) % ring.count]
            let cross = a.longitude * b.latitude - b.longitude * a.latitude
            area += cross
            cx += (a.longitude + b.longitude) * cross
            cy += (a.latitude + b.latitude) * cross
        }
        guard abs(area) > 1e-9 else {
            let n = Double(max(ring.count, 1))
            return GeoPoint(longitude: ring.reduce(0) { $0 + $1.longitude } / n, latitude: ring.reduce(0) { $0 + $1.latitude } / n)
        }
        return GeoPoint(longitude: cx / (3 * area), latitude: cy / (3 * area))
    }
}
