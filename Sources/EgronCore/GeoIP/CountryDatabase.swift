import Foundation

/// Tells which country an address is in, as an ISO 3166 alpha-2 code, or `nil` when it has none.
public typealias CountryLookup = @Sendable (IPAddress) -> String?

/// ISO 3166 alpha-2 country codes, in capitals.
public enum CountryCode {
    /// The code in capitals, or `nil` when it is not two ASCII letters. DB-IP files addresses it cannot place under
    /// "ZZ", which names no country.
    public static func normalize(_ code: String) -> String? {
        // Checked before the case changes: "ß" becomes "SS", which is a country.
        guard code.utf8.count == 2, code.unicodeScalars.allSatisfy({ $0.isASCII && $0.properties.isAlphabetic }) else { return nil }
        let upper = code.uppercased()
        return upper == "ZZ" ? nil : upper
    }

    /// "Germany" for "DE"; the code itself when it has no name.
    public static func name(_ code: String) -> String {
        Locale(identifier: "en_US").localizedString(forRegionCode: code) ?? code
    }

    /// The names of `codes` in alphabetical order.
    public static func names(_ codes: Set<String>) -> [String] {
        codes.map(name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Groupings and islands the system lists as regions but the database files under their countries. A rule for one,
    /// such as the European Union, would match nothing.
    private static let notInDatabase: Set<String> = ["AC", "CP", "CQ", "DG", "EA", "EU", "EZ", "IC", "QO", "TA", "UN"]

    /// Every country the rule editor offers.
    public static let all: [String] = Locale.Region.isoRegions.map(\.identifier)
        .filter { normalize($0) == $0 && !notInDatabase.contains($0) }
}

/// The bundled DB-IP Country Lite database, which decides country rules in the filter, the app and the command line
/// tool. Never a database the user downloaded or added: those only place connections on the map, so every process
/// reaches the same verdict.
public struct CountryDatabase: Sendable {
    public static let fileName = "dbip-country-lite.mmdb"
    static let maxBytes = 64 * 1024 * 1024

    public enum Failure: Error, Equatable, Sendable {
        case size(Int)
        case notCountryLevel(String)
    }

    private let reader: MMDBReader

    /// Maps the file after checking its size, its format and that it holds countries.
    public init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        guard (1...Self.maxBytes).contains(data.count) else { throw Failure.size(data.count) }
        reader = try MMDBReader(data: data)
        guard reader.metadata.databaseType.localizedCaseInsensitiveContains("country") else {
            throw Failure.notCountryLevel(reader.metadata.databaseType)
        }
    }

    /// `nil` for private, link-local and other addresses that are not on the internet, and for unlisted ones.
    /// A NAT64 address is placed by the IPv4 address in it, which is the server an IPv6-only network connects to.
    public func country(of address: IPAddress) -> String? {
        let address = address.nat64IPv4 ?? address
        guard !MMDBGeoIP.isNonRoutable(address) else { return nil }
        return reader.lookup(bytes: address.bytes)?["country"]?["iso_code"]?.stringValue.flatMap(CountryCode.normalize)
    }
}
