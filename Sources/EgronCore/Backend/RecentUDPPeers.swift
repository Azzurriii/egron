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
    public let lifetime: TimeInterval
    public let capacity: Int

    /// - Parameters:
    ///   - lifetime: How long after the last datagram a reply is still accepted.
    ///   - capacity: The most peers remembered; the oldest are forgotten first.
    public init(lifetime: TimeInterval = 300, capacity: Int = 8192) {
        self.lifetime = lifetime
        self.capacity = capacity
    }

    public var count: Int { lastSent.count }

    /// Notes that `pid` sent UDP to `ip`:`port` at `now`.
    public mutating func recordSent(pid: Int32, ip: String, port: UInt16, at now: Date) {
        guard let address = IPAddress(ip) else { return }
        if lastSent.count >= capacity { prune(at: now) }
        if lastSent.count >= capacity, let oldest = lastSent.min(by: { $0.value < $1.value })?.key {
            lastSent[oldest] = nil
        }
        lastSent[Key(pid: pid, ip: address, port: port)] = now
    }

    /// Whether a datagram from `ip`:`port` to `pid` answers traffic that process sent within `lifetime`.
    public func isReply(pid: Int32, from ip: String, port: UInt16, at now: Date) -> Bool {
        guard let address = IPAddress(ip), let sent = lastSent[Key(pid: pid, ip: address, port: port)] else { return false }
        return now.timeIntervalSince(sent) <= lifetime
    }

    /// Forgets peers not sent to within `lifetime`.
    public mutating func prune(at now: Date) {
        lastSent = lastSent.filter { now.timeIntervalSince($0.value) <= lifetime }
    }
}
