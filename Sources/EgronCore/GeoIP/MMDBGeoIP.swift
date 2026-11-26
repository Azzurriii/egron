import Foundation

/// `GeoIPResolving` backed by a local MaxMind-format database (DB-IP Lite, GeoLite2, …).
///
/// * City-level databases give city, country and coordinates.
/// * Country-level databases give the country only; the coordinates then come from the country's label point in
///   the offline `WorldMap`, and `GeoLocation.city` is empty.
/// * Private, loopback, link-local and multicast addresses resolve to `GeoLocation.local` without a lookup.
///
/// Lookups are cached; the type is thread-safe.
public final class MMDBGeoIP: GeoIPResolving, @unchecked Sendable {
    public let reader: MMDBReader
    private let worldMap: WorldMap
    private let lock = NSLock()
    private var cache: [String: GeoLocation?] = [:]
    private static let cacheLimit = 20_000

    public init(reader: MMDBReader, worldMap: WorldMap) {
        self.reader = reader
        self.worldMap = worldMap
    }

    public convenience init(databaseURL: URL, worldMap: WorldMap) throws {
        try self.init(reader: MMDBReader(url: databaseURL), worldMap: worldMap)
    }

    /// "DBIP-Country-Lite", "DBIP-City-Lite", "GeoLite2-City"…
    public var databaseType: String { reader.metadata.databaseType }
    public var buildDate: Date { reader.metadata.buildEpoch }
    /// True when the database can name cities.
    public var isCityLevel: Bool { databaseType.localizedCaseInsensitiveContains("city") }

    public func lookup(ip: String) -> GeoLocation? {
        lock.lock()
        if let hit = cache[ip] { lock.unlock(); return hit }
        lock.unlock()
        let result = resolve(ip)
        lock.lock()
        if cache.count >= Self.cacheLimit { cache.removeAll(keepingCapacity: true) }
        cache[ip] = result
        lock.unlock()
        return result
    }

    private func resolve(_ ip: String) -> GeoLocation? {
        guard let address = IPAddress(ip) else { return nil }
        if Self.isNonRoutable(address) { return .local }
        guard let record = reader.lookup(ip) else { return nil }
        guard let country = record["country"] ?? record["registered_country"],
              let code = country["iso_code"]?.stringValue else { return nil }
        let shape = worldMap.country(code: code)
        let name = country["names"]?["en"]?.stringValue ?? shape?.name
            ?? Locale(identifier: "en_US").localizedString(forRegionCode: code) ?? code
        let city = record["city"]?["names"]?["en"]?.stringValue ?? ""
        if let lat = record["location"]?["latitude"]?.doubleValue, let lon = record["location"]?["longitude"]?.doubleValue {
            return GeoLocation(city: city, country: name, countryCode: code, latitude: lat, longitude: lon)
        }
        // Country-level database: place the result on the country's label point. Countries missing from the
        // outline data set still resolve (for the lists) but carry no coordinates (`GeoLocation.hasCoordinates` is false).
        let point = shape?.labelPoint
        return GeoLocation(city: city, country: name, countryCode: code,
                           latitude: point?.latitude ?? 0, longitude: point?.longitude ?? 0)
    }

    /// RFC 1918 / 4193 private ranges, loopback, link-local, CGNAT, multicast and unspecified addresses.
    static func isNonRoutable(_ address: IPAddress) -> Bool {
        nonRoutable.contains { $0.contains(address) }
    }

    private static let nonRoutable: [CIDR] = [
        "0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12",
        "192.168.0.0/16", "224.0.0.0/4", "255.255.255.255/32",
        "::/127", "fc00::/7", "fe80::/10", "ff00::/8",
    ].compactMap { CIDR($0) }
}
