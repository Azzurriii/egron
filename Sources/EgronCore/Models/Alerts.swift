import Foundation

/// A connection that no rule decided, waiting for the user in Alert mode.
public struct PendingAlert: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var createdAt: Date
    public var app: AppIdentity
    public var endpoint: Endpoint
    public var direction: TrafficDirection
    public var interface: NetworkInterface
    public var pid: Int32?
    public var attemptCount: Int

    public init(id: UUID = UUID(), createdAt: Date = Date(), app: AppIdentity, endpoint: Endpoint,
                direction: TrafficDirection = .outgoing, interface: NetworkInterface = .wifi, pid: Int32? = nil, attemptCount: Int = 1) {
        self.id = id; self.createdAt = createdAt; self.app = app; self.endpoint = endpoint; self.direction = direction
        self.interface = interface; self.pid = pid; self.attemptCount = attemptCount
    }

    /// Alerts with the same key are folded into one and answered together, so the key covers the application, server, port, direction and wire protocol.
    public var dedupeKey: String {
        "\(app.id)|\(endpoint.displayHost)|\(endpoint.port)|\(direction.rawValue)|\(endpoint.transport.wireProtocol.rawValue)"
    }

    public var detailLine: String {
        let directionName = NSLocalizedString(direction.title, comment: "Direction of a connection")
        var s = String(localized: "\(directionName), \(endpoint.transport.title) port \(PortServices.display(endpoint.port))")
        if let helper = app.helperName { s = String(localized: "\(s), via \(helper)") }
        return s
    }

    public var request: ConnectionRequest { ConnectionRequest(app: app, endpoint: endpoint, direction: direction, interface: interface) }
}

/// The user's answer to a `PendingAlert`.
public struct AlertDecision: Sendable, Codable, Hashable {
    public enum ServerScope: String, Sendable, Codable, CaseIterable, Hashable { case host, domain, any }
    public enum PortScope: String, Sendable, Codable, CaseIterable, Hashable { case one, any }
    /// How long an answer lasts. Raw values are stored in settings, so existing ones never change.
    public enum Remember: String, Sendable, Codable, CaseIterable, Hashable {
        case once
        case fiveMinutes, fifteenMinutes, thirtyMinutes, oneHour, oneDay, oneWeek
        case untilQuit, untilLogout, untilRestart
        case forever

        /// The time limit of a timed answer, in seconds.
        public var duration: TimeInterval? {
            switch self {
            case .fiveMinutes: 300
            case .fifteenMinutes: 900
            case .thirtyMinutes: 1800
            case .oneHour: 3600
            case .oneDay: 86_400
            case .oneWeek: 604_800
            case .once, .untilQuit, .untilLogout, .untilRestart, .forever: nil
            }
        }

        /// The lifetime of the rule this answer makes, or `nil` for `.once`, which makes no rule.
        public func lifetime(now: Date) -> RuleLifetime? {
            switch self {
            case .once: nil
            case .fiveMinutes, .fifteenMinutes, .thirtyMinutes, .oneHour, .oneDay, .oneWeek: .until(now.addingTimeInterval(duration ?? 0))
            case .untilQuit: .untilQuit
            case .untilLogout: .untilLogout
            case .untilRestart: .untilRestart
            case .forever: .forever
            }
        }

        public var title: String {
            switch self {
            case .once: "Once"
            case .fiveMinutes, .fifteenMinutes, .thirtyMinutes, .oneHour, .oneDay, .oneWeek: "For " + RuleLifetime.durationTitle(duration ?? 0)
            case .untilQuit: "Until Quit"
            case .untilLogout: "Until Logout"
            case .untilRestart: "Until Restart"
            case .forever: "Forever"
            }
        }

        /// The choices in menu order, split where a divider goes.
        public static let menuGroups: [[Remember]] = [
            [.once],
            [.fiveMinutes, .fifteenMinutes, .thirtyMinutes, .oneHour, .oneDay, .oneWeek],
            [.untilQuit, .untilLogout, .untilRestart],
            [.forever],
        ]
    }

    /// Who decided. Only `.user` is an answer; the others are Egron releasing a connection nobody could be asked about.
    public enum Origin: String, Sendable, Codable, Hashable {
        case user
        case alertsOff
        case queueFull
    }

    public var action: RuleAction
    public var serverScope: ServerScope
    public var portScope: PortScope
    public var remember: Remember
    public var origin: Origin

    public init(action: RuleAction, serverScope: ServerScope = .domain, portScope: PortScope = .one, remember: Remember = .forever,
                origin: Origin = .user) {
        self.action = action; self.serverScope = serverScope; self.portScope = portScope; self.remember = remember; self.origin = origin
    }

    public static func quick(_ action: RuleAction) -> AlertDecision { AlertDecision(action: action) }

    /// The rule this decision creates, or `nil` for `.once` (which only affects the one connection).
    public func makeRule(for alert: PendingAlert, groupID: UUID, now: Date = Date()) -> Rule? {
        guard let lifetime = remember.lifetime(now: now) else { return nil }
        let server: ServerMatcher
        switch serverScope {
        case .any: server = .any
        case .host:
            if let h = alert.endpoint.host { server = .host(h) } else if let c = CIDR(alert.endpoint.ip) { server = .cidr(c) } else { server = .any }
        case .domain:
            if let h = alert.endpoint.host { server = .domain(DomainName.baseDomain(of: h)) }
            else if let c = CIDR(alert.endpoint.ip) { server = .cidr(c) } else { server = .any }
        }
        let port: PortMatcher = portScope == .one ? .single(alert.endpoint.port) : .any
        let cond = RuleCondition(app: .app(alert.app.ref()), server: server, port: port, transport: .any,
                                 direction: alert.direction == .incoming ? .incoming : .outgoing)
        return Rule(action: action, condition: cond, createdAt: now, lifetime: lifetime, groupID: groupID)
    }

    public func summary(for alert: PendingAlert, bundle: Bundle = .main) -> String {
        let server: String
        switch serverScope {
        case .host: server = alert.endpoint.displayHost
        case .domain:
            server = alert.endpoint.host.map { String(localized: "any server in \(DomainName.baseDomain(of: $0))", bundle: bundle) } ?? alert.endpoint.ip
        case .any: server = String(localized: "any server", bundle: bundle)
        }
        let port = portScope == .one
            ? String(localized: "on port \(String(alert.endpoint.port))", bundle: bundle)
            : String(localized: "on any port", bundle: bundle)
        let dur: String
        switch remember {
        case .once: dur = String(localized: "for this connection only", bundle: bundle)
        case .untilQuit: dur = String(localized: "until \(alert.app.name) quits", bundle: bundle)
        case .untilLogout: dur = String(localized: "until you log out", bundle: bundle)
        case .untilRestart: dur = String(localized: "until the next restart", bundle: bundle)
        case .forever: dur = String(localized: "from now on", bundle: bundle)
        case .fiveMinutes, .fifteenMinutes, .thirtyMinutes, .oneHour, .oneDay, .oneWeek:
            dur = bundle.localizedString(forKey: "for " + RuleLifetime.durationTitle(remember.duration ?? 0).lowercased(), value: nil, table: nil)
        }
        let source = alert.direction == .incoming ? server : alert.app.name
        let destination = alert.direction == .incoming ? alert.app.name : server
        return String(localized: "Your choice applies to \(source) → \(destination), \(port), \(dur).", bundle: bundle)
    }
}
