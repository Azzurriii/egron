import Foundation

/// Where Egron places this Mac on the map.
public enum HomeLocationSource: String, Sendable, Codable, CaseIterable, Hashable {
    /// The country set in Language & Region, drawn at its centre. Needs no permission and contacts nothing.
    case region
    /// This Mac's position from Location Services, read only while this is chosen and kept in memory.
    case locationServices
    /// A spot the user chose on the map.
    case pinned
}

public enum HomeLocation {
    /// Decimal places kept from a Location Services fix: about a kilometre, more than the map can show.
    static let fixPrecision = 100.0

    /// The location "You" is drawn at. Location Services and a pin fall back to the region while they have no
    /// position (no fix yet, access denied, nothing pinned), so the map never loses its marker.
    public static func resolve(source: HomeLocationSource, region: GeoLocation?, pinned: GeoPoint?, fix: GeoPoint?) -> GeoLocation? {
        switch source {
        case .region:
            return region
        case .locationServices:
            return fix.flatMap { located($0, name: "This Mac") } ?? region
        case .pinned:
            return pinned.flatMap { located($0, name: "Pinned location") } ?? region
        }
    }

    /// Rounds a Location Services fix so no more than the map needs is ever held.
    public static func coarse(latitude: Double, longitude: Double) -> GeoPoint {
        GeoPoint(longitude: (longitude * fixPrecision).rounded() / fixPrecision,
                 latitude: (latitude * fixPrecision).rounded() / fixPrecision)
    }

    public static func isValid(_ p: GeoPoint) -> Bool {
        p.latitude.isFinite && p.longitude.isFinite && abs(p.latitude) <= 90 && abs(p.longitude) <= 180
            && !(p.latitude == 0 && p.longitude == 0)
    }

    /// The country is left out: a point near a border may lie in another country than the region's.
    private static func located(_ p: GeoPoint, name: String) -> GeoLocation? {
        guard isValid(p) else { return nil }
        return GeoLocation(city: name, country: "", countryCode: "", latitude: p.latitude, longitude: p.longitude)
    }
}
