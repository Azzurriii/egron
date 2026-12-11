import Foundation
import EgronCore

/// The host names the filter judges connections by, shared by the content filter and the DNS proxy, which run in
/// this one process. The filter learns names from plain DNS it sees; the proxy from every lookup it answers.
final class SharedHostNames: @unchecked Sendable {
    static let shared = SharedHostNames()

    private let lock = NSLock()
    private var cache = HostNameCache()

    /// A `nil` scope makes the answer evidence for every process (see `HostNameCache`).
    func record(name: String, addresses: [String], at now: Date, scope: String?) {
        lock.withLock { cache.record(name: name, addresses: addresses, at: now, scope: scope) }
    }

    func attribution(claimed: String?, address: String, scope: String?, at now: Date) -> HostAttribution {
        lock.withLock { HostAttribution.resolve(claimed: claimed, address: address, names: cache, scope: scope, at: now) }
    }
}
