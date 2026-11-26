import Foundation

/// The outcome of evaluating a connection against the rules.
public struct Verdict: Sendable, Codable, Hashable {
    public enum Source: Sendable, Codable, Hashable {
        case rule(UUID)
        case blocklist(id: UUID, entry: String)
        /// Nothing matched; the operating mode decided.
        case modeDefault(OperatingMode)
        /// Nothing matched an incoming connection; the profile's incoming default decided.
        case incomingDefault
        /// The user answered an alert with "Once": applies to that connection only, no rule exists.
        case oneTimeDecision
        /// The filter is switched off, so nothing is evaluated and everything is allowed.
        case filterDisabled
    }

    public var action: RuleAction
    public var source: Source
    /// Human readable: "Allow Slack → any server in slack.com".
    public var reason: String

    public init(action: RuleAction, source: Source, reason: String) {
        self.action = action; self.source = source; self.reason = reason
    }

    public var matchedRuleID: UUID? { if case .rule(let id) = source { id } else { nil } }
    public var matchedBlocklistID: UUID? { if case .blocklist(let id, _) = source { id } else { nil } }
    /// True when a rule or blocklist (not a default) decided.
    public var isExplicit: Bool { matchedRuleID != nil || matchedBlocklistID != nil }
}

/// The attributes of a connection attempt that rules are evaluated against.
public struct ConnectionRequest: Sendable, Hashable {
    public var app: AppIdentity
    public var host: String?
    public var ip: String?
    public var port: UInt16
    public var transport: TransportProtocol
    public var direction: TrafficDirection
    public var interface: NetworkInterface

    public init(app: AppIdentity, host: String?, ip: String?, port: UInt16, transport: TransportProtocol = .tcp,
                direction: TrafficDirection = .outgoing, interface: NetworkInterface = .wifi) {
        self.app = app; self.host = host.map(DomainName.normalize); self.ip = ip; self.port = port
        self.transport = transport; self.direction = direction; self.interface = interface
    }

    public init(app: AppIdentity, endpoint: Endpoint, direction: TrafficDirection = .outgoing, interface: NetworkInterface = .wifi) {
        self.init(app: app, host: endpoint.host, ip: endpoint.ip, port: endpoint.port, transport: endpoint.transport,
                  direction: direction, interface: interface)
    }
}
