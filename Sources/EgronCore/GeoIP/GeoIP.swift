import Foundation

/// Offline address-to-location lookup. Results are approximate (city level at best) and no address ever
/// leaves the Mac. Implementations must be fast, synchronous and `Sendable`. The product ships no data in this
/// module: a conforming type (backed by a local database) is injected into `AppModel`.
public protocol GeoIPResolving: Sendable {
    /// `nil` when the address is unknown. Private ranges should resolve to `GeoLocation.local`.
    func lookup(ip: String) -> GeoLocation?
}
