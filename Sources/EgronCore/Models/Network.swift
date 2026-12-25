import Foundation

/// Transport protocol as shown in the UI. QUIC runs over UDP: a rule for `.udp` matches QUIC flows.
public enum TransportProtocol: String, Sendable, Codable, CaseIterable, Hashable {
    case tcp, udp, quic, icmp

    public var title: String { self == .icmp ? "ICMP" : rawValue.uppercased() }
    public var wireProtocol: TransportProtocol { self == .quic ? .udp : self }
}

public enum TrafficDirection: String, Sendable, Codable, CaseIterable, Hashable {
    case outgoing, incoming

    public var title: String { self == .outgoing ? "Outgoing" : "Incoming" }
}

public struct NetworkInterface: Sendable, Codable, Hashable {
    public enum Kind: String, Sendable, Codable, Hashable { case wifi, ethernet, vpn, loopback, other }
    public var name: String
    public var kind: Kind

    public init(name: String, kind: Kind) { self.name = name; self.kind = kind }

    public static let wifi = NetworkInterface(name: "en0", kind: .wifi)
    public static let ethernet = NetworkInterface(name: "en5", kind: .ethernet)
    public static let loopback = NetworkInterface(name: "lo0", kind: .loopback)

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
    public var country: String
    /// ISO 3166 alpha-2, or "LAN" for local addresses.
    public var countryCode: String
    public var latitude: Double
    public var longitude: Double
    /// State, province or other first-level subdivision, when the database knows it. Tells apart cities that share a name.
    public var region: String?

    /// One per city (and region) within a country; country-level results share the country's id.
    public var id: String { "\(countryCode)/\(region ?? "")/\(city)" }
    public init(country: String, countryCode: String, latitude: Double, longitude: Double) {
        self.init(city: "", country: country, countryCode: countryCode, latitude: latitude, longitude: longitude)
    }
    public var isLocal: Bool { countryCode == "LAN" }
    public var shortName: String { isLocal ? "Local network" : (city.isEmpty ? country : "\(city), \(countryCode)") }
    /// "Springfield, Illinois, United States": the most precise name, for detail views.
    public var placeName: String {
        guard !isLocal else { return "Local network" }
        return [city, region ?? "", country].filter { !$0.isEmpty }.reduce(into: [String]()) { out, part in
            if out.last != part { out.append(part) }
        }.joined(separator: ", ")
    }
    public var longName: String { isLocal ? "Local network" : (city.isEmpty ? country : "\(city), \(country)") }
    /// False when the position is unknown (local addresses, or a country missing from the offline outline data). Such locations are stored as 0°, 0°, which no real lookup returns; never draw them on the map.
    public var hasCoordinates: Bool { !isLocal && latitude.isFinite && longitude.isFinite && !(latitude == 0 && longitude == 0) }
    public var hasCity: Bool { !city.isEmpty && !isLocal }

    public init(city: String, country: String, countryCode: String, latitude: Double, longitude: Double, region: String? = nil) {
        self.city = city; self.country = country; self.countryCode = countryCode
        self.latitude = latitude; self.longitude = longitude
        self.region = region.flatMap { $0.isEmpty ? nil : $0 }
    }

    public static let local = GeoLocation(city: "Local", country: "Local network", countryCode: "LAN", latitude: 0, longitude: 0)
}

/// The network (autonomous system) that announces an address. A CDN or cloud provider serves many unrelated sites, so
/// this names the network and never the owner of the server.
public struct AutonomousSystem: Sendable, Codable, Hashable {
    public var number: UInt32
    public var name: String

    public init(number: UInt32, name: String) { self.number = number; self.name = name }

    /// "Fastly, Inc. (AS54113)"
    public var label: String { name.isEmpty ? "AS\(number)" : "\(name) (AS\(number))" }
}

public struct Endpoint: Sendable, Codable, Hashable {
    public var host: String?
    public var ip: String
    public var port: UInt16
    public var transport: TransportProtocol
    public var geo: GeoLocation?
    public var network: AutonomousSystem?
    /// Whether `ip` was inside a subnet of one of this Mac's interfaces when the connection was seen; `nil` when not checked.
    public var onLocalSubnet: Bool?

    public init(host: String?, ip: String, port: UInt16, transport: TransportProtocol, geo: GeoLocation? = nil,
                network: AutonomousSystem? = nil, onLocalSubnet: Bool? = nil) {
        self.host = host.map(DomainName.normalize); self.ip = ip; self.port = port; self.transport = transport; self.geo = geo
        self.network = network; self.onLocalSubnet = onLocalSubnet
    }

    public var displayHost: String { host ?? ip }
    public var networkLabel: String { network?.label ?? (geo?.isLocal == true ? "Local network" : "Unknown") }
    public var portAndProtocol: String { "\(port) \(transport.title)" }
}
