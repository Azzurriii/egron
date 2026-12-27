import Foundation

public enum ConnectionState: String, Sendable, Codable, Hashable {
    case established, closed, blocked, datagram
}

/// A flow record: one application talking to one remote endpoint over one protocol, aggregated over time.
public struct Connection: Sendable, Codable, Hashable, Identifiable {
    /// Stable key `appID|host-or-ip|port|protocol|direction`. See `makeID`.
    public var id: String
    public var app: AppIdentity
    public var endpoint: Endpoint
    public var direction: TrafficDirection
    public var interface: NetworkInterface
    public var state: ConnectionState
    public var bytesSent: UInt64
    public var bytesReceived: UInt64
    public var connectionCount: Int
    public var firstSeen: Date
    public var lastSeen: Date
    public var establishedAt: Date?
    public var isLive: Bool
    public var pid: Int32?
    /// What was decided for this flow (never `.ask`: undecided connections are pending alerts, not connections).
    public var verdict: Verdict

    public init(id: String? = nil, app: AppIdentity, endpoint: Endpoint, direction: TrafficDirection = .outgoing,
                interface: NetworkInterface = .wifi, state: ConnectionState = .established, bytesSent: UInt64 = 0,
                bytesReceived: UInt64 = 0, connectionCount: Int = 1, firstSeen: Date = Date(), lastSeen: Date? = nil,
                establishedAt: Date? = nil, isLive: Bool = false, pid: Int32? = nil, verdict: Verdict) {
        self.id = id ?? Connection.makeID(app: app, endpoint: endpoint, direction: direction)
        self.app = app; self.endpoint = endpoint; self.direction = direction; self.interface = interface; self.state = state
        self.bytesSent = bytesSent; self.bytesReceived = bytesReceived; self.connectionCount = connectionCount
        self.firstSeen = firstSeen; self.lastSeen = lastSeen ?? firstSeen; self.establishedAt = establishedAt
        self.isLive = isLive; self.pid = pid; self.verdict = verdict
    }

    public static func makeID(app: AppIdentity, endpoint: Endpoint, direction: TrafficDirection) -> String {
        "\(app.id)|\(endpoint.displayHost)|\(endpoint.port)|\(endpoint.transport.rawValue)|\(direction.rawValue)"
    }

    public var isDenied: Bool { verdict.action == .deny }

    public func stateDescription(now: Date = Date()) -> String {
        switch state {
        case .established:
            guard let since = establishedAt else { return String(localized: "Established") }
            let age = Formatting.relativeTime(from: since, to: now, nowLabel: "")
            return age.isEmpty ? String(localized: "Established just now") : String(localized: "Established for \(age)")
        case .closed: return String(localized: "Closed")
        case .blocked: return String(localized: "Blocked before connect")
        case .datagram: return String(localized: "Datagram")
        }
    }
}

public enum ConnectionEvent: Sendable {
    /// A flow was opened or re-opened. A known id has its `connectionCount` incremented and its state, verdict and liveness replaced.
    case opened(Connection)
    /// Byte counters moved. Values are deltas since the last event for this flow.
    case traffic(id: String, bytesSent: UInt64, bytesReceived: UInt64, at: Date)
    case closed(id: String, at: Date)
    /// The application quit. `untilQuit` rules for it are removed.
    case appTerminated(appID: String, at: Date)
    /// The backend released a held alert itself (a rule decides it now, or it timed out); the alert must leave the queue.
    case alertWithdrawn(id: UUID)
}
