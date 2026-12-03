import Foundation

/// The UDP servers each process has recently sent to, so their replies are not mistaken for incoming connections.
///
/// macOS can report a datagram that answers an app's own UDP traffic (QUIC, DNS, VPN tunnels) as a new
/// *inbound* flow: when the reply arrives on a second flow while the first is open, or after the first flow was
/// closed. Such a datagram comes from an address and port the same process sent to moments before. A datagram
/// from a peer the process never contacted is still a real incoming connection.
///
/// Not thread-safe; the caller serializes access.
public struct RecentUDPPeers: Sendable {
    private struct Key: Hashable {
        var pid: Int32
        var ip: IPAddress
        var port: UInt16
    }

    private var lastSent: [Key: Date] = [:]
    /// Every `recordSent` in order, oldest first from `head`. An entry whose time no longer matches `lastSent` was
    /// refreshed later and is skipped; this keeps eviction O(1) amortized instead of a scan of every peer.
    private var order: [(key: Key, at: Date)] = []
    private var head = 0
    public let lifetime: TimeInterval
    public let capacity: Int

    /// - Parameters:
    ///   - lifetime: How long after the last datagram a reply is still accepted.
    ///   - capacity: The most peers remembered; the oldest are forgotten first.
    public init(lifetime: TimeInterval = 300, capacity: Int = 8192) {
        self.lifetime = lifetime
        self.capacity = max(1, capacity)
    }

    public var count: Int { lastSent.count }

    /// Notes that `pid` sent UDP to `ip`:`port` at `now`.
    public mutating func recordSent(pid: Int32, ip: String, port: UInt16, at now: Date) {
        guard let address = IPAddress(ip) else { return }
        let key = Key(pid: pid, ip: address, port: port)
        lastSent[key] = now
        order.append((key, now))
        while head < order.count, lastSent.count > capacity || now.timeIntervalSince(order[head].at) > lifetime {
            let oldest = order[head]
            head += 1
            if lastSent[oldest.key] == oldest.at { lastSent[oldest.key] = nil }
        }
        compact()
    }

    /// Whether a datagram from `ip`:`port` to `pid` answers traffic that process sent within `lifetime`.
    public func isReply(pid: Int32, from ip: String, port: UInt16, at now: Date) -> Bool {
        guard let address = IPAddress(ip), let sent = lastSent[Key(pid: pid, ip: address, port: port)] else { return false }
        return now.timeIntervalSince(sent) <= lifetime
    }

    /// Forgets peers not sent to within `lifetime`.
    public mutating func prune(at now: Date) {
        lastSent = lastSent.filter { now.timeIntervalSince($0.value) <= lifetime }
        order = lastSent.map { ($0.key, $0.value) }.sorted { $0.at < $1.at }
        head = 0
    }

    /// Drops consumed and superseded entries once they outnumber the live ones, so `order` stays proportional to
    /// the peers remembered even when the same peers are refreshed over and over.
    private mutating func compact() {
        guard head > 1024 || order.count - head > 4 * max(capacity, 256) else { return }
        if order.count - head > 4 * max(capacity, 256) {
            order = order[head...].filter { lastSent[$0.key] == $0.at }
        } else {
            order.removeFirst(head)
        }
        head = 0
    }
}
