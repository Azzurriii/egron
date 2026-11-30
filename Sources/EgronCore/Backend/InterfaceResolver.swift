import Foundation
import Darwin
import CoreWLAN

/// Maps local addresses, routes and interface names to `NetworkInterface` values.
///
/// The address table and route lookups are cached for a few seconds.
public final class InterfaceResolver: @unchecked Sendable {
    private let lock = NSLock()
    private var byAddress: [String: String] = [:]
    private var subnets: [CIDR] = []
    private var routes: [String: (name: String?, at: Date)] = [:]
    private var wifiNames: Set<String> = []
    private var loadedAt = Date.distantPast
    private static let maxAge: TimeInterval = 5
    private static let routeCacheLimit = 4096

    public init() {}

    /// The interface that owns `localAddress` (an IPv4 or IPv6 literal), or `nil` when no interface has it.
    public func interface(forLocalAddress localAddress: String) -> NetworkInterface? {
        guard let address = IPAddress(localAddress) else { return nil }
        refreshIfNeeded()
        let name = lock.withLock { byAddress[address.description] }
        return name.map(interface(named:))
    }

    /// Whether `remoteAddress` is inside the subnet of one of this Mac's physical interfaces (Wi-Fi, Ethernet, bridges).
    /// VPN tunnels and loopback do not count, so a VPN's address range is not treated as the local network.
    public func isOnLocalSubnet(_ remoteAddress: String) -> Bool {
        guard let address = IPAddress(remoteAddress) else { return false }
        refreshIfNeeded()
        return lock.withLock { subnets.contains { $0.contains(address) } }
    }

    static func isTunnelOrLoopback(_ name: String) -> Bool {
        ["lo", "utun", "ipsec", "ppp", "tun", "tap"].contains(where: name.hasPrefix)
    }

    /// The prefix length of a contiguous netmask, or `nil` for a non-contiguous one.
    static func prefixLength(ofMask mask: [UInt8]) -> Int? {
        var length = 0, ended = false
        for byte in mask {
            for bit in (0..<8).reversed() {
                if byte & (1 << bit) != 0 { if ended { return nil }; length += 1 } else { ended = true }
            }
        }
        return length
    }

    /// The interface the kernel routes traffic for `remoteAddress` through.
    ///
    /// Used for new outgoing flows, which are usually not bound to a local address yet.
    public func interface(routingTo remoteAddress: String) -> NetworkInterface? {
        guard let address = IPAddress(remoteAddress) else { return nil }
        let key = address.description, now = Date()
        if let hit = lock.withLock({ routes[key] }), now.timeIntervalSince(hit.at) < Self.maxAge {
            return hit.name.map(interface(named:))
        }
        let name = Self.routedInterfaceName(to: address)
        lock.withLock {
            if routes.count >= Self.routeCacheLimit { routes.removeAll(keepingCapacity: true) }
            routes[key] = (name, now)
        }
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
        var nets: [CIDR] = []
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
                guard let address = IPAddress(text) else { continue }
                let name = String(cString: entry.pointee.ifa_name)
                table[address.description] = name
                if !Self.isTunnelOrLoopback(name), let maskAddress = entry.pointee.ifa_netmask,
                   let prefix = Self.prefixLength(ofMask: Self.addressBytes(maskAddress, family: family)), prefix > 0,
                   let net = CIDR("\(address)/\(prefix)") {
                    nets.append(net)
                }
            }
        }
        let wifi = Set(CWWiFiClient.shared().interfaceNames() ?? [])
        lock.withLock { byAddress = table; subnets = nets; wifiNames = wifi; loadedAt = Date() }
    }

    /// The raw address bytes of a netmask sockaddr. Netmask sockaddrs can be shorter than a full sockaddr_in(6);
    /// missing bytes are zero.
    private static func addressBytes(_ sa: UnsafeMutablePointer<sockaddr>, family: Int32) -> [UInt8] {
        let length = Int(sa.pointee.sa_len)
        let raw = UnsafeRawPointer(sa)
        let (offset, count) = family == AF_INET
            ? (MemoryLayout<sockaddr_in>.offset(of: \sockaddr_in.sin_addr)!, 4)
            : (MemoryLayout<sockaddr_in6>.offset(of: \sockaddr_in6.sin6_addr)!, 16)
        return (0..<count).map { i in offset + i < length ? raw.load(fromByteOffset: offset + i, as: UInt8.self) : 0 }
    }

    /// Asks the routing table (`RTM_GET` on a `PF_ROUTE` socket) which interface serves `address`.
    /// This only queries the kernel; no packet is sent and no flow is created.
    static func routedInterfaceName(to address: IPAddress) -> String? {
        let fd = socket(PF_ROUTE, SOCK_RAW, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var destination: [UInt8]
        if address.isIPv4 {
            var sin = sockaddr_in()
            sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sin.sin_family = sa_family_t(AF_INET)
            withUnsafeMutableBytes(of: &sin.sin_addr) { $0.copyBytes(from: address.bytes) }
            destination = withUnsafeBytes(of: &sin) { Array($0) }
        } else {
            var sin6 = sockaddr_in6()
            sin6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            sin6.sin6_family = sa_family_t(AF_INET6)
            withUnsafeMutableBytes(of: &sin6.sin6_addr) { $0.copyBytes(from: address.bytes) }
            destination = withUnsafeBytes(of: &sin6) { Array($0) }
        }
        var link = sockaddr_dl()
        link.sdl_len = UInt8(MemoryLayout<sockaddr_dl>.size)
        link.sdl_family = sa_family_t(AF_LINK)
        let linkBytes = withUnsafeBytes(of: &link) { Array($0) }

        let pid = getpid()
        let sequence = Int32.random(in: 1...Int32.max)
        var header = rt_msghdr()
        header.rtm_version = UInt8(RTM_VERSION)
        header.rtm_type = UInt8(RTM_GET)
        header.rtm_flags = RTF_UP | RTF_HOST | RTF_GATEWAY | RTF_STATIC
        header.rtm_addrs = RTA_DST | RTA_IFP
        header.rtm_pid = pid
        header.rtm_seq = sequence
        header.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size + destination.count + linkBytes.count)
        let message = withUnsafeBytes(of: &header) { Array($0) } + destination + linkBytes
        guard message.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == message.count else { return nil }

        var reply = [UInt8](repeating: 0, count: 2048)
        for _ in 0..<16 {
            let count = reply.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            guard count >= MemoryLayout<rt_msghdr>.size else { return nil }
            let answer = reply.withUnsafeBytes { $0.loadUnaligned(as: rt_msghdr.self) }
            guard answer.rtm_pid == pid, answer.rtm_seq == sequence, answer.rtm_type == UInt8(RTM_GET) else { continue }
            guard answer.rtm_errno == 0, answer.rtm_index > 0 else { return nil }
            var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
            guard if_indextoname(UInt32(answer.rtm_index), &name) != nil else { return nil }
            return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        return nil
    }
}
