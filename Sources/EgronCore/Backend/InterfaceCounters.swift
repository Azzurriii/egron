import Darwin

/// Bytes the Mac's network interfaces received and sent since they came up, from the kernel's 64-bit counters
/// (the interface MIB, `net.link.generic.ifdata.<index>.general`, the source of `netstat -ib`). The routing table
/// dump (`NET_RT_IFLIST2`) is not used: it hands ordinary processes counters cut to 32 bits, which wrap every 4 GB.
/// Unlike the filter's flow reports, the counters include connections that were open before Egron started, which
/// the filter never sees.
///
/// Loopback is left out, and so are point to point interfaces (VPN tunnels), whose traffic also crosses a physical
/// interface and would be counted twice. Reading is local: nothing leaves the Mac.
public enum InterfaceCounters {
    public struct Sample: Sendable, Hashable {
        public var received: UInt64
        public var sent: UInt64
        public init(received: UInt64, sent: UInt64) { self.received = received; self.sent = sent }
    }

    /// Counters by interface index.
    public typealias Snapshot = [UInt32: Sample]

    /// The counters of every interface that is up, or nil when the interfaces could not be listed.
    public static func read() -> Snapshot? {
        guard let list = if_nameindex() else { return nil }
        defer { if_freenameindex(list) }
        var result: Snapshot = [:]
        var i = 0
        while list[i].if_index != 0 {
            let index = list[i].if_index
            if let sample = sample(index: index) { result[index] = sample }
            i += 1
        }
        return result
    }

    private static func sample(index: UInt32) -> Sample? {
        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(bitPattern: index), IFDATA_GENERAL]
        var data = ifmibdata()
        var length = MemoryLayout<ifmibdata>.size
        guard sysctl(&mib, UInt32(mib.count), &data, &length, nil, 0) == 0, length == MemoryLayout<ifmibdata>.size else { return nil }
        let flags = Int32(bitPattern: data.ifmd_flags)
        guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, flags & IFF_POINTOPOINT == 0 else { return nil }
        return Sample(received: data.ifmd_data.ifi_ibytes, sent: data.ifmd_data.ifi_obytes)
    }
}

/// Turns successive interface snapshots into bytes moved since the previous one.
public struct InterfaceRateMeter: Sendable {
    private var last: InterfaceCounters.Snapshot?

    public init() {}

    /// Bytes received and sent since the previous snapshot, or nil for the first one. An interface whose counters
    /// went down (it was reset or replaced) or that is new adds nothing for this interval.
    public mutating func bytesSinceLast(_ snapshot: InterfaceCounters.Snapshot) -> InterfaceCounters.Sample? {
        defer { last = snapshot }
        guard let last else { return nil }
        var total = InterfaceCounters.Sample(received: 0, sent: 0)
        for (index, now) in snapshot {
            guard let before = last[index] else { continue }
            if now.received >= before.received { total.received &+= now.received - before.received }
            if now.sent >= before.sent { total.sent &+= now.sent - before.sent }
        }
        return total
    }
}
