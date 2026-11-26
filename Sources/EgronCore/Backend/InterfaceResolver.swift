import Foundation
import Darwin
import CoreWLAN

/// Maps interface names and local addresses to `NetworkInterface` values (name plus kind).
/// The address table is read from the system (`getifaddrs`) and refreshed at most every few seconds.
public final class InterfaceResolver: @unchecked Sendable {
    private let lock = NSLock()
    private var byAddress: [String: String] = [:]
    private var wifiNames: Set<String> = []
    private var loadedAt = Date.distantPast
    private static let maxAge: TimeInterval = 5

    public init() {}

    /// The interface that owns `localAddress` (an IPv4 or IPv6 literal), or `nil` when no interface has it.
    public func interface(forLocalAddress localAddress: String) -> NetworkInterface? {
        guard let address = IPAddress(localAddress) else { return nil }
        refreshIfNeeded()
        let name = lock.withLock { byAddress[address.description] }
        return name.map(interface(named:))
    }

    public func interface(named name: String) -> NetworkInterface {
        refreshIfNeeded()
        let isWiFi = lock.withLock { wifiNames.contains(name) }
        let kind: NetworkInterface.Kind
        if name.hasPrefix("lo") { kind = .loopback }
        else if ["utun", "ipsec", "ppp", "tun", "tap"].contains(where: name.hasPrefix) { kind = .vpn }
        else if isWiFi { kind = .wifi }
        else if name.hasPrefix("en") || name.hasPrefix("bridge") { kind = .ethernet }
        else { kind = .other }
        return NetworkInterface(name: name.isEmpty ? "unknown" : name, kind: kind)
    }

    private func refreshIfNeeded() {
        let stale = lock.withLock { Date().timeIntervalSince(loadedAt) > Self.maxAge }
        guard stale else { return }
        var table: [String: String] = [:]
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0, let first = list {
            defer { freeifaddrs(list) }
            var cursor: UnsafeMutablePointer<ifaddrs>? = first
            while let entry = cursor {
                defer { cursor = entry.pointee.ifa_next }
                guard let sa = entry.pointee.ifa_addr else { continue }
                let family = Int32(sa.pointee.sa_family)
                guard family == AF_INET || family == AF_INET6 else { continue }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let length = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
                guard getnameinfo(sa, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
                var text = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if let zone = text.firstIndex(of: "%") { text = String(text[..<zone]) }
                if let address = IPAddress(text) { table[address.description] = String(cString: entry.pointee.ifa_name) }
            }
        }
        let wifi = Set(CWWiFiClient.shared().interfaceNames() ?? [])
        lock.withLock { byAddress = table; wifiNames = wifi; loadedAt = Date() }
    }
}
