import Foundation

public enum ConnectionState: String, Sendable, Codable, Hashable {
    case established, closed, blocked, datagram
}

/// A flow record: one application talking to one remote endpoint over one protocol, aggregated over time.
/// This is what the Network Monitor lists (an app row expands into its server rows).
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
    /// How many times this flow was opened.
    public var connectionCount: Int
    public var firstSeen: Date
    public var lastSeen: Date
    /// When the currently open connection was established.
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

    /// "Established for 41 min", "Established just now", "Closed", "Blocked before connect", "Datagram"
    public func stateDescription(now: Date = Date()) -> String {
        switch state {
        case .established:
            guard let since = establishedAt else { return "Established" }
            let age = Formatting.relativeTime(from: since, to: now, nowLabel: "")
            return age.isEmpty ? "Established just now" : "Established for \(age)"
        case .closed: return "Closed"
        case .blocked: return "Blocked before connect"
        case .datagram: return "Datagram"
        }
    }
}

/// Events a `FilterBackend` emits about connections.
public enum ConnectionEvent: Sendable {
    /// A flow was opened (or re-opened). If the id is already known its `connectionCount` is incremented by
    /// `connection.connectionCount` and state/verdict/live are replaced.
    case opened(Connection)
    /// Byte counters moved. Values are deltas since the last event for this flow.
    case traffic(id: String, bytesSent: UInt64, bytesReceived: UInt64, at: Date)
    case closed(id: String, at: Date)
    /// The application quit. `untilQuit` rules for it are removed.
    case appTerminated(appID: String, at: Date)
    /// The backend stopped holding the connection of a pending alert without the user's answer: a rule decides it
    /// now, or it was not answered in time. The alert must leave the queue.
    case alertWithdrawn(id: UUID)
}
