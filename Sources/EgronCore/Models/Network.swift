import Foundation

/// Transport protocol as shown in the UI. QUIC runs over UDP: a rule for `.udp` matches QUIC flows.
public enum TransportProtocol: String, Sendable, Codable, CaseIterable, Hashable {
    case tcp, udp, quic, icmp

    public var title: String { self == .icmp ? "ICMP" : rawValue.uppercased() }
    /// The protocol as the kernel sees it (QUIC -> UDP).
    public var wireProtocol: TransportProtocol { self == .quic ? .udp : self }
}

/// Direction of a connection relative to this Mac.
public enum TrafficDirection: String, Sendable, Codable, CaseIterable, Hashable {
    case outgoing, incoming

    public var title: String { self == .outgoing ? "Outgoing" : "Incoming" }
}

/// A network interface a connection used.
public struct NetworkInterface: Sendable, Codable, Hashable {
    public enum Kind: String, Sendable, Codable, Hashable { case wifi, ethernet, vpn, loopback, other }
    public var name: String   // "en0"
    public var kind: Kind

    public init(name: String, kind: Kind) { self.name = name; self.kind = kind }

    public static let wifi = NetworkInterface(name: "en0", kind: .wifi)
    public static let ethernet = NetworkInterface(name: "en5", kind: .ethernet)
    public static let loopback = NetworkInterface(name: "lo0", kind: .loopback)

    /// "Wi-Fi (en0)"
    public var displayName: String {
        switch kind {
        case .wifi: "Wi-Fi (\(name))"
        case .ethernet: "Ethernet (\(name))"
        case .vpn: "VPN (\(name))"
        case .loopback: "Loopback (\(name))"
        case .other: name
        }
    }
}

/// Approximate location of an address from the local GeoIP table. Never precise.
public struct GeoLocation: Sendable, Codable, Hashable, Identifiable {
    public var city: String
    /// Country name, e.g. "United States".
    public var country: String
    /// ISO 3166 alpha-2, or "LAN" for local addresses.
    public var countryCode: String
    public var latitude: Double
    public var longitude: Double

    public var id: String { "\(countryCode)/\(city)" }
    /// Country-level result: `city` is empty and the coordinates are the country's label point.
    public init(country: String, countryCode: String, latitude: Double, longitude: Double) {
        self.init(city: "", country: country, countryCode: countryCode, latitude: latitude, longitude: longitude)
    }
    public var isLocal: Bool { countryCode == "LAN" }
    /// "Ashburn, US"
    public var shortName: String { isLocal ? "Local network" : (city.isEmpty ? country : "\(city), \(countryCode)") }
    /// "Ashburn, United States"
    public var longName: String { isLocal ? "Local network" : (city.isEmpty ? country : "\(city), \(country)") }
    /// False for country-level results, where `city` is empty and the coordinates are the country's label point.
    /// False when the position is unknown (local addresses, or a country missing from the offline outline data).
    /// Such locations are stored as 0°, 0°, which no real lookup returns; never draw them on the map.
    public var hasCoordinates: Bool { !isLocal && latitude.isFinite && longitude.isFinite && !(latitude == 0 && longitude == 0) }
    public var hasCity: Bool { !city.isEmpty && !isLocal }

    public init(city: String, country: String, countryCode: String, latitude: Double, longitude: Double) {
        self.city = city; self.country = country; self.countryCode = countryCode
        self.latitude = latitude; self.longitude = longitude
    }

    public static let local = GeoLocation(city: "Local", country: "Local network", countryCode: "LAN", latitude: 0, longitude: 0)
}

/// The remote side of a connection.
public struct Endpoint: Sendable, Codable, Hashable {
    /// Host name when known (from DNS / SNI). `nil` for address-only connections.
    public var host: String?
    public var ip: String
    public var port: UInt16
    public var transport: TransportProtocol
    public var geo: GeoLocation?

    public init(host: String?, ip: String, port: UInt16, transport: TransportProtocol, geo: GeoLocation? = nil) {
        self.host = host.map(DomainName.normalize); self.ip = ip; self.port = port; self.transport = transport; self.geo = geo
    }

    /// Host name if known, otherwise the address.
    public var displayHost: String { host ?? ip }
    /// "443 TCP"
    public var portAndProtocol: String { "\(port) \(transport.title)" }
}
