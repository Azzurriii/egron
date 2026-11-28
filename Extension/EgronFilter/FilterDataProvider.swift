import Foundation
@preconcurrency import NetworkExtension
import Network
import EgronCore
import os

/// The content filter. The system hands it every new socket flow; it identifies the originating process,
/// evaluates the rules (the same deterministic `RuleEngine` the app uses) and allows, drops, or (in Alert mode
/// with the app connected) holds the flow until the user answers.
///
/// Behaviour that matters:
/// * Rules are enforced with the app closed: the last configuration is persisted by the extension.
/// * A connection no rule decides in Alert mode is **allowed** when no app is connected to ask (the menu bar app
///   normally is). Holding it forever would break networking for the whole Mac.
/// * A held connection that is not answered within `alertTimeout` is denied.
/// * Byte counts come from the system's flow reports. The only payload the extension reads is DNS answers
///   (plain UDP port 53): the names and addresses in them tell it which name a connection to a bare address is
///   for, so host rules and blocklists also cover processes that resolve names themselves. Lookups made over
///   encrypted DNS are not visible, and those connections are matched by address only.
final class FilterDataProvider: NEFilterDataProvider, @unchecked Sendable {
    private let log = Logger(subsystem: FilterIPC.extensionBundleID, category: "filter")
    private let resolver = AppIdentityResolver()
    private let interfaces = InterfaceResolver()
    private let lock = NSLock()
    private var engine = RuleEngine(FilterConfiguration())
    private var enabled = true

    private struct Held { var flow: NEFilterSocketFlow; var connection: Connection; var alert: PendingAlert }
    private var held: [UUID: Held] = [:]
    /// Flows we are accounting for, by the flow's identifier.
    private var tracked: [UUID: Connection] = [:]
    /// Last byte totals reported per flow (reports carry running totals for the flow).
    private var counters: [UUID: (received: UInt64, sent: UInt64)] = [:]
    /// Names recently resolved, by address (from DNS answers).
    private var names = HostNameCache()
    private static let alertTimeout = FilterIPC.alertTimeout

    // MARK: Lifecycle

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        if let saved = Self.loadConfiguration() { engine = RuleEngine(saved) }
        let server = IPCServer.shared
        server.onConfiguration = { [weak self] config in self?.apply(config) }
        server.onEnabled = { [weak self] on in self?.lock.withLock { self?.enabled = on } }
        server.onResolve = { [weak self] id, allow, origin in self?.resolve(id, allow: allow, origin: origin) }
        server.isEnabled = { [weak self] in self?.lock.withLock { self?.enabled ?? true } ?? true }
        server.waitingAlerts = { [weak self] in
            guard let self else { return [] }
            return self.lock.withLock { self.held.values.map(\.alert) }.sorted { $0.createdAt < $1.createdAt }
        }

        // Send every flow to handleNewFlow.
        let settings = NEFilterSettings(rules: [], defaultAction: .filterData)
        nonisolated(unsafe) let done = completionHandler
        apply(settings) { [log] error in
            if let error { log.error("apply settings failed: \(error.localizedDescription, privacy: .public)") }
            done(error)
        }
    }

    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        let pending = lock.withLock { () -> [Held] in
            let all = Array(held.values); held.removeAll(); return all
        }
        // Do not leave connections hanging when the filter goes away.
        for item in pending { resumeFlow(item.flow, with: NEFilterNewFlowVerdict.allow()) }
        completionHandler()
    }

    private func apply(_ configuration: FilterConfiguration) {
        let compiled = RuleEngine(configuration)
        lock.withLock { engine = compiled }
        Self.saveConfiguration(configuration)
        // A new rule may decide connections that are waiting for an answer.
        let waiting = lock.withLock { held }
        for (id, item) in waiting {
            let verdict = compiled.evaluate(ConnectionRequest(app: item.connection.app, endpoint: item.connection.endpoint,
                                                              direction: item.connection.direction, interface: item.connection.interface), now: Date())
            if verdict.action != .ask { finish(id, verdict: verdict) }
        }
    }

    // MARK: Flows

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard let socketFlow = flow as? NEFilterSocketFlow, let remote = Self.remote(of: socketFlow) else { return .allow() }
        let (currentEngine, isEnabled) = lock.withLock { (engine, enabled) }
        guard isEnabled, currentEngine.configuration.filterEnabled else { return .allow() }

        let app = identity(of: flow)
        let direction: TrafficDirection = flow.direction == .inbound ? .incoming : .outgoing
        let transport: TransportProtocol
        switch socketFlow.socketProtocol {
        case IPPROTO_TCP: transport = .tcp
        case IPPROTO_UDP: transport = remote.port == 443 ? .quic : .udp
        case IPPROTO_ICMP, IPPROTO_ICMPV6: transport = .icmp
        default: transport = .udp
        }
        // The name the process gave when it connected, else the name last resolved to this address.
        let host = socketFlow.remoteHostname.flatMap { $0.isEmpty || IPAddress($0) != nil ? nil : $0 }
            ?? (direction == .outgoing ? lock.withLock { names.name(for: remote.ip, at: Date()) } : nil)
        let endpoint = Endpoint(host: host, ip: remote.ip, port: remote.port, transport: transport)
        // The interface the flow is bound to, from its local address. Flows that are not bound yet (most new
        // outbound flows) report "unknown", and interface-specific rules do not match them.
        let interface = Self.localAddress(of: socketFlow).flatMap { interfaces.interface(forLocalAddress: $0) }
            ?? NetworkInterface(name: "unknown", kind: .other)
        let now = Date()
        let verdict = currentEngine.evaluate(ConnectionRequest(app: app, endpoint: endpoint, direction: direction, interface: interface), now: now)

        var connection = Connection(app: app, endpoint: endpoint, direction: direction, interface: interface,
                                    state: transport == .tcp ? .established : .datagram, firstSeen: now,
                                    establishedAt: transport == .tcp ? now : nil, isLive: true,
                                    pid: Self.pid(of: flow), verdict: verdict)
        switch verdict.action {
        case .allow:
            let verdict = allowAndTrack(flow, connection)
            // An allowed DNS lookup: let it through and read the answers that come back.
            guard socketFlow.socketProtocol == IPPROTO_UDP, remote.port == 53, direction == .outgoing else { return verdict }
            let inspect = NEFilterNewFlowVerdict.filterDataVerdict(withFilterInbound: true, peekInboundBytes: Int.max,
                                                                   filterOutbound: false, peekOutboundBytes: 0)
            inspect.shouldReport = verdict.shouldReport
            inspect.statisticsReportFrequency = verdict.statisticsReportFrequency
            return inspect
        case .deny:
            connection.state = .blocked; connection.isLive = false; connection.establishedAt = nil
            IPCServer.shared.send(.opened(connection))
            return .drop()
        case .ask:
            guard IPCServer.shared.hasClient else {
                connection.verdict = Verdict(action: .allow, source: .modeDefault(currentEngine.configuration.mode),
                                             reason: "No rule matched. Allowed because Egron was not running to ask")
                return allowAndTrack(flow, connection)
            }
            let alert = PendingAlert(createdAt: now, app: app, endpoint: endpoint, direction: direction, interface: interface, pid: connection.pid)
            lock.withLock { held[alert.id] = Held(flow: socketFlow, connection: connection, alert: alert) }
            IPCServer.shared.send(.alert(alert))
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.alertTimeout) { [weak self] in
                self?.finish(alert.id, verdict: Verdict(action: .deny, source: .oneTimeDecision, reason: "Denied because the alert was not answered in time"))
            }
            return .pause()
        }
    }

    private func allowAndTrack(_ flow: NEFilterFlow, _ connection: Connection) -> NEFilterNewFlowVerdict {
        lock.withLock { tracked[flow.identifier] = connection }
        IPCServer.shared.send(.opened(connection))
        let verdict = NEFilterNewFlowVerdict.allow()
        verdict.shouldReport = true
        verdict.statisticsReportFrequency = .medium
        return verdict
    }

    /// DNS answers of a lookup that was allowed. Always passes the data on unchanged.
    override func handleInboundData(from flow: NEFilterFlow, readBytesStartOffset offset: Int, readBytes: Data) -> NEFilterDataVerdict {
        if let answer = DNSMessage.answers(in: readBytes) {
            lock.withLock { names.record(name: answer.name, addresses: answer.addresses, at: Date()) }
        }
        return NEFilterDataVerdict(passBytes: readBytes.count, peekBytes: Int.max)
    }

    private func resolve(_ alertID: UUID, allow: Bool, origin: AlertDecision.Origin) {
        let mode = lock.withLock { engine.configuration.mode }
        let verdict: Verdict
        switch origin {
        case .user:
            verdict = Verdict(action: allow ? .allow : .deny, source: .oneTimeDecision, reason: allow ? "Allowed by you" : "Denied by you")
        case .alertsOff:
            verdict = Verdict(action: allow ? .allow : .deny, source: .modeDefault(mode),
                              reason: "No rule matched. \(allow ? "Allowed" : "Denied") because alerts are switched off")
        case .queueFull:
            verdict = Verdict(action: allow ? .allow : .deny, source: .modeDefault(mode),
                              reason: "No rule matched. \(allow ? "Allowed" : "Denied") because too many alerts were waiting")
        }
        finish(alertID, verdict: verdict)
    }

    /// Releases a held flow with the given verdict. Safe to call more than once.
    private func finish(_ alertID: UUID, verdict: Verdict) {
        guard var item = lock.withLock({ held.removeValue(forKey: alertID) }) else { return }
        // The app keeps the alert on screen until it hears that the connection is no longer waiting.
        IPCServer.shared.send(.alertClosed(id: alertID))
        item.connection.verdict = verdict
        if verdict.action == .deny {
            item.connection.state = .blocked; item.connection.isLive = false; item.connection.establishedAt = nil
            IPCServer.shared.send(.opened(item.connection))
            resumeFlow(item.flow, with: NEFilterNewFlowVerdict.drop())
        } else {
            resumeFlow(item.flow, with: allowAndTrack(item.flow, item.connection))
        }
    }

    // MARK: Reports (byte counts)

    override func handle(_ report: NEFilterReport) {
        guard let flow = report.flow else { return }
        let id = flow.identifier
        let now = Date()
        switch report.event {
        case .statistics, .flowClosed:
            let closing = report.event == .flowClosed
            guard let connection = lock.withLock({ closing ? tracked.removeValue(forKey: id) : tracked[id] }) else { return }
            let totalIn = UInt64(max(0, report.bytesInboundCount)), totalOut = UInt64(max(0, report.bytesOutboundCount))
            let last = lock.withLock { () -> (received: UInt64, sent: UInt64) in
                let previous = counters[id] ?? (0, 0)
                if closing { counters[id] = nil } else { counters[id] = (totalIn, totalOut) }
                return previous
            }
            let received = totalIn >= last.received ? totalIn - last.received : totalIn
            let sent = totalOut >= last.sent ? totalOut - last.sent : totalOut
            if received > 0 || sent > 0 {
                IPCServer.shared.send(.traffic(id: connection.id, bytesSent: sent, bytesReceived: received, at: now))
                IPCServer.shared.send(.sample(app: connection.app, bytesIn: received, bytesOut: sent, at: now))
            }
            if closing { IPCServer.shared.send(.closed(id: connection.id, at: now)) }
        default:
            break
        }
    }

    // MARK: Flow metadata

    private static func remote(of flow: NEFilterSocketFlow) -> (ip: String, port: UInt16)? {
        guard case .hostPort(let host, let port)? = flow.remoteFlowEndpoint else { return nil }
        let text: String
        switch host {
        case .ipv4(let a): text = "\(a)"
        case .ipv6(let a): text = "\(a)"
        case .name(let n, _): text = n
        @unknown default: return nil
        }
        // Drop a zone id ("fe80::1%en0") and normalise.
        let bare = text.split(separator: "%").first.map(String.init) ?? text
        guard let address = IPAddress(bare) else { return nil }
        return (address.description, port.rawValue)
    }

    private static func localAddress(of flow: NEFilterSocketFlow) -> String? {
        guard case .hostPort(let host, _)? = flow.localFlowEndpoint else { return nil }
        let text: String
        switch host {
        case .ipv4(let a): text = "\(a)"
        case .ipv6(let a): text = "\(a)"
        default: return nil
        }
        return text.split(separator: "%").first.map(String.init)
    }

    private static func pid(of flow: NEFilterFlow) -> Int32? {
        guard let token = flow.sourceProcessAuditToken ?? flow.sourceAppAuditToken, token.count == MemoryLayout<audit_token_t>.size else { return nil }
        let audit = token.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }
        let pid = audit_token_to_pid(audit)
        return pid > 0 ? pid : nil
    }

    private func identity(of flow: NEFilterFlow) -> AppIdentity {
        if let pid = Self.pid(of: flow) {
            return resolver.identity(pid: pid, fallbackName: "pid \(pid)")
        }
        // No audit token: the system did not attribute the flow to a process.
        return AppIdentity(name: "Unknown process", path: "", signing: CodeSigning(kind: .unsigned), id: "process:unknown")
    }

    // MARK: Persisted configuration

    private static var configurationURL: URL? {
        guard let dir = try? FileManager.default.url(for: .applicationSupportDirectory, in: .localDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(FilterIPC.extensionBundleID, isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir.appendingPathComponent("configuration.json")
    }

    private static func loadConfiguration() -> FilterConfiguration? {
        guard let url = configurationURL, let data = try? Data(contentsOf: url) else { return nil }
        return FilterIPC.decode(FilterConfiguration.self, from: data)
    }

    private static func saveConfiguration(_ configuration: FilterConfiguration) {
        guard let url = configurationURL, let data = FilterIPC.encode(configuration) else { return }
        try? data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
