import SwiftUI
import EgronCore

/// The "Show" filter of the Map toolbar.
enum MapShow: String, CaseIterable, Identifiable {
    case all, allowed, denied
    var id: String { rawValue }
    var title: String {
        switch self { case .all: "All"; case .allowed: "Allowed"; case .denied: "Denied" }
    }

    func includes(_ c: Connection) -> Bool {
        switch self { case .all: true; case .allowed: !c.isDenied; case .denied: c.isDenied }
    }
}

/// Pins and per-country totals for the current filters, computed in one pass over the flow table.
///
/// `AppModel.mapPins` / `countryStats` have no allowed/denied parameter, so the Map aggregates itself with the same
/// rules (local addresses and flows without a location are skipped; pins group by `GeoLocation.id`). Pin bytes are
/// kept as well so the hover tooltip can show data per pin.
struct MapAggregate: Equatable {
    var pins: [MapPin]
    var pinBytes: [String: UInt64]
    var countries: [CountryStat]

    static let empty = MapAggregate(pins: [], pinBytes: [:], countries: [])

    static func make(from connections: [Connection], show: MapShow = .all, appID: String? = nil) -> MapAggregate {
        var pins: [String: MapPin] = [:]
        var pinBytes: [String: UInt64] = [:]
        var countries: [String: CountryStat] = [:]
        for c in connections where (appID == nil || c.app.id == appID) && show.includes(c) {
            guard let g = c.endpoint.geo, !g.isLocal else { continue }
            let bytes = c.bytesSent + c.bytesReceived
            var p = pins[g.id] ?? MapPin(id: g.id, city: g.city, country: g.country, countryCode: g.countryCode,
                                         latitude: g.latitude, longitude: g.longitude, connections: 0, denied: 0)
            p.connections += c.connectionCount
            if c.isDenied { p.denied += c.connectionCount }
            pins[g.id] = p
            pinBytes[g.id, default: 0] += bytes
            var s = countries[g.countryCode] ?? CountryStat(countryCode: g.countryCode, country: g.country, connections: 0, denied: 0, bytes: 0)
            s.connections += c.connectionCount
            if c.isDenied { s.denied += c.connectionCount }
            s.bytes += bytes
            countries[g.countryCode] = s
        }
        return MapAggregate(
            pins: pins.values.sorted { $0.connections != $1.connections ? $0.connections > $1.connections : $0.id < $1.id },
            pinBytes: pinBytes,
            countries: countries.values.sorted { $0.connections != $1.connections ? $0.connections > $1.connections : $0.countryCode < $1.countryCode })
    }

    var maxCountryConnections: Int { countries.map(\.connections).max() ?? 0 }
    var maxPinConnections: Int { pins.map(\.connections).max() ?? 0 }

    func stat(for code: String?) -> CountryStat? {
        guard let code else { return nil }
        return countries.first { $0.countryCode == code }
    }

    /// True when the location database answered with countries only (every pin has an empty city).
    var isCountryLevel: Bool { !pins.isEmpty && pins.allSatisfy { $0.city.isEmpty } }

    /// Projected pins, largest first so small pins are drawn (and hit) on top. Pins without valid coordinates
    /// (a country missing from the outline data yields NaN) are dropped: they stay in the country list only.
    func marks() -> [MapPinMark] {
        pins.compactMap { pin in
            MapProjection.project(latitude: pin.latitude, longitude: pin.longitude).map {
                MapPinMark(id: pin.id, countryCode: pin.countryCode, base: $0, connections: pin.connections, isDenied: pin.allDenied)
            }
        }
    }
}
