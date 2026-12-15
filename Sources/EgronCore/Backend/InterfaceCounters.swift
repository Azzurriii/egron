import Darwin

public enum InterfaceCounters {
    public struct Sample: Sendable, Hashable {
        public var received: UInt64
        public var sent: UInt64
        public init(received: UInt64, sent: UInt64) { self.received = received; self.sent = sent }
    }

    public typealias Snapshot = [UInt32: Sample]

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

public struct InterfaceRateMeter: Sendable {
    private var last: InterfaceCounters.Snapshot?

    public init() {}

    public mutating func bytesSinceLast(_ snapshot: InterfaceCounters.Snapshot?) -> InterfaceCounters.Sample? {
        defer { last = snapshot }
        guard let snapshot, let last else { return nil }
        var total = InterfaceCounters.Sample(received: 0, sent: 0)
        var hasBaseline = false
        for (index, now) in snapshot {
            guard let before = last[index] else { continue }
            hasBaseline = true
            if now.received >= before.received { total.received &+= now.received - before.received }
            if now.sent >= before.sent { total.sent &+= now.sent - before.sent }
        }
        return hasBaseline ? total : nil
    }
}
