import Foundation

/// Offline address-to-location lookup. Results are approximate (city level at best) and no address leaves the Mac.
/// Implementations must be fast, synchronous and `Sendable`.
public protocol GeoIPResolving: Sendable {
    /// `nil` when the address is unknown. Private ranges should resolve to `GeoLocation.local`.
    func lookup(ip: String) -> GeoLocation?
    /// The network that announces the address, or `nil` when it is unknown or private.
    func network(ip: String) -> AutonomousSystem?
}
