import Foundation
import Network
import EgronCore
import os

/// Answers the lookups the DNS proxy receives: through the encrypted DNS server, the network's DNS server for
/// exceptions, or itself for the encrypted server's own name (asked by other apps; the clients here never look it
/// up). Every answer it relays is recorded in `SharedHostNames`, so the filter keeps its host name evidence while
/// lookups are encrypted.
final class DNSRelay: @unchecked Sendable {
    static let shared = DNSRelay()

    private let log = Logger(subsystem: FilterIPC.extensionBundleID, category: "dns")
    private let queue = DispatchQueue(label: FilterIPC.extensionBundleID + ".dns")
    private let lock = NSLock()
    private var configuration: EncryptedDNSConfiguration?
    // The proxy may start before the content filter after an extension restart.
    private var lockdown = FilterDataProvider.loadConfiguration()?.lockdown ?? false

    func setLockdown(_ on: Bool) {
        lock.withLock {
            lockdown = on
            if on {
                client?.close()
                client = nil
            }
        }
    }

    private var client: EncryptedDNSClient?
    private var lastStatus: EncryptedDNSStatus?
    private var outage = EncryptedDNSOutage()
    static let timeout: TimeInterval = 5

    private init() {
        configuration = Self.loadConfiguration()
    }

    // MARK: - Configuration

    func apply(_ new: EncryptedDNSConfiguration) {
        lock.withLock {
            if new.upstream != configuration?.upstream {
                client?.close()
                client = nil
            }
            // The app may have shown "Waiting for the first lookup" since: report the next result again.
            lastStatus = nil
            outage = EncryptedDNSOutage()
            configuration = new
        }
        Self.saveConfiguration(new)
    }

    /// The last status, for an app that just connected.
    var status: EncryptedDNSStatus? { lock.withLock { lastStatus } }

    private func report(_ status: EncryptedDNSStatus) {
        let changed = lock.withLock { () -> Bool in
            guard lastStatus != status else { return false }
            lastStatus = status
            return true
        }
        if changed { IPCServer.shared.send(.encryptedDNS(status)) }
    }

    private func encryptedClient(for upstream: DNSUpstream) -> EncryptedDNSClient? {
        lock.withLock {
            guard !lockdown else { return nil }
            if let client, client.upstream == upstream { return client }
            client?.close()
            let made: EncryptedDNSClient = switch upstream.transport {
            case .https: DoHClient(upstream)
            case .tls: DoTClient(upstream, queue: queue)
            case .quic: DoQClient(upstream, queue: queue)
            }
            client = made
            return made
        }
    }

    // MARK: - Lookups

    /// Where a lookup came from, to decide whose evidence its answer is.
    struct Source {
        /// The DNS server the lookup was sent to.
        var server: NWEndpoint
        /// The process that sent it; `nil` when it cannot be identified.
        var app: AppIdentity?
        var overTCP: Bool
    }

    /// Answers one DNS message. `reply` is called once, with `nil` when there is nothing to send back.
    func answer(_ query: Data, from source: Source, reply: @escaping @Sendable (Data?) -> Void) {
        guard query.count >= 12, query.count <= DNSWire.maxMessageSize else { reply(nil); return }
        let question = DNSWire.question(in: query)
        let now = Date()
        guard let configuration = lock.withLock({ lockdown ? nil : configuration }) else {
            // Turned on before the app sent where lookups go: nothing leaves unencrypted.
            reply(question.map { DNSWire.failure(for: query, $0) })
            return
        }
        // A message the proxy cannot read (an update, several questions) still goes where ordinary lookups go.
        let route = question.map { configuration.route(for: $0.name, at: now) }
            ?? configuration.upstream.map { .encrypted($0) } ?? .network
        switch route {
        case .server(let addresses):
            reply(question.map { DNSWire.answer(for: query, $0, addresses: addresses) })
        case .network:
            forwardToNetwork(query, question, source, reply: reply)
        case .encrypted(let upstream):
            guard let client = encryptedClient(for: upstream) else { reply(nil); return }
            if configuration.fallback == .useNetworkDNS {
                // A server known to be down is not waited for. One lookup at a time still goes to it, to notice
                // when it is back.
                let probe = lock.withLock { () -> Bool? in outage.isDown(at: now) ? outage.startProbe() : nil }
                if let probe {
                    forwardToNetwork(query, question, source, reply: reply)
                    guard probe else { return }
                    client.send(query) { [weak self] result in
                        guard let self else { return }
                        self.lock.withLock { self.outage.endProbe(result, at: Date()) }
                        if case .success(let response) = result {
                            self.report(.encrypted)
                            self.record(response, for: question, scope: DNSEvidence.scope(fromEncryptedServer: true, app: source.app))
                        }
                    }
                    return
                }
            }
            client.send(query) { [weak self] result in
                guard let self else { reply(nil); return }
                self.lock.withLock { self.outage.record(result, at: Date()) }
                switch result {
                case .success(let response):
                    self.report(.encrypted)
                    self.record(response, for: question, scope: DNSEvidence.scope(fromEncryptedServer: true, app: source.app))
                    reply(response)
                case .failure(let error):
                    self.log.error("encrypted DNS failed: \(error.description, privacy: .public)")
                    // A client closed for a new configuration says nothing about the server.
                    if error != .stopped { self.report(.failing(error.description)) }
                    if configuration.fallback == .useNetworkDNS {
                        self.forwardToNetwork(query, question, source, reply: reply)
                    } else {
                        reply(question.map { DNSWire.failure(for: query, $0) })
                    }
                }
            }
        }
    }

    /// Sends the lookup unencrypted to the server it was addressed to.
    private func forwardToNetwork(_ query: Data, _ question: DNSQuestion?, _ source: Source, reply: @escaping @Sendable (Data?) -> Void) {
        guard !lock.withLock({ lockdown }) else { reply(nil); return }
        let scope = DNSEvidence.scope(fromEncryptedServer: false, app: source.app)
        PlainDNSExchange.run(query, to: source.server, overTCP: source.overTCP, queue: queue, timeout: Self.timeout) { [weak self] response in
            if let response { self?.record(response, for: question, scope: scope) }
            reply(response ?? question.map { DNSWire.failure(for: query, $0) })
        }
    }

    /// Records an answer that matches its question. `scope` is `nil` when the answer must not be recorded.
    private func record(_ response: Data, for question: DNSQuestion?, scope: String??) {
        guard case .some(let scope) = scope, let answer = DNSEvidence.answer(in: response, to: question) else { return }
        SharedHostNames.shared.record(name: answer.name, addresses: answer.addresses, at: Date(), scope: scope)
    }

    // MARK: - Persisted configuration

    private static let configurationName = "encrypted-dns.json"

    private static func loadConfiguration() -> EncryptedDNSConfiguration? {
        guard let url = FilterDataProvider.storageURL?.appendingPathComponent(configurationName),
              let data = try? Data(contentsOf: url) else { return nil }
        return FilterIPC.decode(EncryptedDNSConfiguration.self, from: data)
    }

    private static func saveConfiguration(_ configuration: EncryptedDNSConfiguration) {
        guard let url = FilterDataProvider.storageDirectory?.appendingPathComponent(configurationName),
              let data = FilterIPC.encode(configuration) else { return }
        try? data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

// MARK: - Encrypted DNS clients

protocol EncryptedDNSClient: AnyObject, Sendable {
    var upstream: DNSUpstream { get }
    func send(_ query: Data, completion: @escaping @Sendable (Result<Data, DNSUpstreamError>) -> Void)
    func close()
}

/// DNS over HTTPS through URLSession (HTTP/2 and HTTP/3, connection reuse). URLSession looks up the server's name
/// itself, and the proxy refuses lookups of this process, so that lookup would go out unencrypted to the network's
/// DNS server. Instead the process's name resolution is pinned to the server: lookups go to it over DNS over HTTPS,
/// bootstrapped from its configured addresses, and fail when it cannot be reached.
final class DoHClient: EncryptedDNSClient, @unchecked Sendable {
    let upstream: DNSUpstream
    private let session: URLSession
    private let lock = NSLock()
    private var closed = false

    init(_ upstream: DNSUpstream) {
        self.upstream = upstream
        if let url = upstream.url {
            let servers = upstream.addresses.map { NWEndpoint.hostPort(host: NWEndpoint.Host($0), port: 443) }
            NWParameters.PrivacyContext.default.requireEncryptedNameResolution(true, fallbackResolver: .https(url, serverAddresses: servers))
            NWParameters.PrivacyContext.default.flushCache()
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = DNSRelay.timeout
        config.timeoutIntervalForResource = DNSRelay.timeout
        config.waitsForConnectivity = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        session = URLSession(configuration: config)
    }

    func send(_ query: Data, completion: @escaping @Sendable (Result<Data, DNSUpstreamError>) -> Void) {
        guard let url = upstream.url, let id = DNSWire.id(of: query) else { completion(.failure(.badResponse)); return }
        // A task made on an invalidated session raises, and `DNSRelay` may close this client while a lookup is sent.
        let task = lock.withLock { () -> URLSessionDataTask? in
            guard !closed else { return nil }
            return session.dataTask(with: DNSOverHTTPS.request(query, to: url, timeout: DNSRelay.timeout)) { body, response, error in
                if let error {
                    completion(.failure((error as? URLError).map { DNSUpstreamError($0) } ?? .unreachable("The server could not be reached")))
                    return
                }
                completion(DNSOverHTTPS.response(body ?? Data(), response, id: id))
            }
        }
        guard let task else { completion(.failure(.stopped)); return }
        task.resume()
    }

    /// `DNSRelay` closes a client before it makes the next one, so the next DNS over HTTPS client pins its own server.
    func close() {
        lock.withLock {
            guard !closed else { return }
            closed = true
            session.invalidateAndCancel()
            NWParameters.PrivacyContext.default.requireEncryptedNameResolution(false, fallbackResolver: nil)
            NWParameters.PrivacyContext.default.flushCache()
        }
    }
}

/// DNS over TLS: one connection to the server's address, lookups pipelined on it with IDs of its own.
final class DoTClient: EncryptedDNSClient, @unchecked Sendable {
    let upstream: DNSUpstream
    private let queue: DispatchQueue
    private var connection: NWConnection?
    /// The current connection got through to the server.
    private var ready = false
    private var framer = DNSStreamFramer()
    private var addressIndex = 0
    private var nextID: UInt16 = 1
    private var sequence: UInt64 = 0
    private struct Pending {
        var originalID: UInt16
        /// Tells a lookup from a later one that got the same ID.
        var sequence: UInt64
        var completion: @Sendable (Result<Data, DNSUpstreamError>) -> Void
    }
    private var pending: [UInt16: Pending] = [:]
    private var closed = false

    init(_ upstream: DNSUpstream, queue: DispatchQueue) {
        self.upstream = upstream
        self.queue = queue
    }

    func send(_ query: Data, completion: @escaping @Sendable (Result<Data, DNSUpstreamError>) -> Void) {
        queue.async { [self] in
            guard !closed, let originalID = DNSWire.id(of: query) else { completion(.failure(.stopped)); return }
            guard pending.count < 1_000 else { completion(.failure(.busy)); return }
            var free = nextID
            while pending[free] != nil { free &+= 1 }
            nextID = free &+ 1
            let id = free
            sequence += 1
            let token = sequence
            pending[id] = Pending(originalID: originalID, sequence: token, completion: completion)
            let connection = connection ?? connect()
            connection.send(content: DNSWire.framed(DNSWire.withID(id, query)), completion: .contentProcessed { [weak self] error in
                guard let error, let self else { return }
                self.queue.async { self.fail(connection, DNSUpstreamError(error)) }
            })
            queue.asyncAfter(deadline: .now() + DNSRelay.timeout) { [weak self] in
                guard let self, self.pending[id]?.sequence == token else { return }
                self.pending.removeValue(forKey: id)?.completion(.failure(.timedOut))
            }
        }
    }

    func close() {
        queue.async { [self] in
            closed = true
            connection?.cancel()
            connection = nil
            failAll(.stopped)
        }
    }

    private func connect() -> NWConnection {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, upstream.host)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        // An address that drops packets fails in the time a lookup waits, so the next connection tries another.
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(DNSRelay.timeout)
        let parameters = NWParameters(tls: tls, tcp: tcp)
        let address = upstream.addresses[addressIndex % upstream.addresses.count]
        let c = NWConnection(host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: upstream.port)!, using: parameters)
        framer = DNSStreamFramer()
        connection = c
        ready = false
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c else { return }
            switch state {
            case .ready:
                if c === self.connection { self.ready = true }
            case .failed(let error), .waiting(let error):
                self.fail(c, DNSUpstreamError(error))
            case .cancelled:
                self.fail(c, .unreachable("The connection closed"))
            default:
                break
            }
        }
        c.start(queue: queue)
        receive(on: c)
        return c
    }

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self, weak c] data, _, complete, error in
            guard let self, let c else { return }
            if let data, !data.isEmpty, c === self.connection {
                for message in self.framer.append(data) {
                    guard let id = DNSWire.id(of: message), let waiting = self.pending.removeValue(forKey: id) else { continue }
                    waiting.completion(.success(DNSWire.withID(waiting.originalID, message)))
                }
            }
            if complete || error != nil {
                // The server closes idle connections; the next lookup opens a new one.
                self.fail(c, error.map { DNSUpstreamError($0) } ?? .unreachable("The server closed the connection"))
            } else {
                self.receive(on: c)
            }
        }
    }

    /// Drops a broken connection and fails what was waiting on it. Call on `queue`.
    private func fail(_ c: NWConnection, _ error: DNSUpstreamError) {
        guard c === connection else { return }
        connection = nil
        c.stateUpdateHandler = nil
        c.cancel()
        // An address that never connected is skipped next time; a connection that closed after working is not.
        if !ready { addressIndex += 1 }
        ready = false
        failAll(error)
    }

    private func failAll(_ error: DNSUpstreamError) {
        let waiting = pending.values
        pending.removeAll()
        for item in waiting { item.completion(.failure(error)) }
    }
}

/// DNS over QUIC (RFC 9250): one QUIC connection to the server's address, each lookup on a stream of its own,
/// sent with ID 0 and length-prefixed, the stream closed after the query.
final class DoQClient: EncryptedDNSClient, @unchecked Sendable {
    let upstream: DNSUpstream
    private let queue: DispatchQueue
    private var group: NWConnectionGroup?
    private var ready = false
    private var addressIndex = 0
    private var sequence: UInt64 = 0
    private struct Lookup {
        var originalID: UInt16
        var query: Data
        var stream: NWConnection?
        var completion: @Sendable (Result<Data, DNSUpstreamError>) -> Void
    }
    private var lookups: [UInt64: Lookup] = [:]
    private var closed = false

    init(_ upstream: DNSUpstream, queue: DispatchQueue) {
        self.upstream = upstream
        self.queue = queue
    }

    func send(_ query: Data, completion: @escaping @Sendable (Result<Data, DNSUpstreamError>) -> Void) {
        queue.async { [self] in
            guard !closed, let originalID = DNSWire.id(of: query) else { completion(.failure(.stopped)); return }
            guard lookups.count < 1_000 else { completion(.failure(.busy)); return }
            sequence += 1
            let token = sequence
            lookups[token] = Lookup(originalID: originalID, query: DNSWire.withID(0, query), completion: completion)
            let group = group ?? connect()
            if ready { open(token, on: group) }
            queue.asyncAfter(deadline: .now() + DNSRelay.timeout) { [weak self, weak group] in
                guard let self, self.lookups[token] != nil else { return }
                // A connection that never came up is dropped, so the next lookup tries the server's next address.
                if let group, group === self.group, !self.ready {
                    self.fail(group, .timedOut)
                } else {
                    self.finish(token, .failure(.timedOut))
                }
            }
        }
    }

    func close() {
        queue.async { [self] in
            closed = true
            group?.stateUpdateHandler = nil
            group?.cancel()
            group = nil
            failAll(.stopped)
        }
    }

    private func connect() -> NWConnectionGroup {
        let quic = NWProtocolQUIC.Options(alpn: ["doq"])
        sec_protocol_options_set_tls_server_name(quic.securityProtocolOptions, upstream.host)
        quic.direction = .bidirectional
        quic.idleTimeout = 30_000
        let address = upstream.addresses[addressIndex % upstream.addresses.count]
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: upstream.port)!)
        let g = NWConnectionGroup(with: NWMultiplexGroup(to: endpoint), using: NWParameters(quic: quic))
        group = g
        ready = false
        g.stateUpdateHandler = { [weak self, weak g] state in
            guard let self, let g, g === self.group else { return }
            switch state {
            case .ready:
                self.ready = true
                for (token, lookup) in self.lookups where lookup.stream == nil { self.open(token, on: g) }
            case .failed(let error):
                self.fail(g, DNSUpstreamError(error))
            case .cancelled:
                self.fail(g, .unreachable("The connection closed"))
            default:
                // Waiting is often brief while the path settles; a lookup that waits too long times out.
                break
            }
        }
        // The server never opens streams of its own in DNS over QUIC.
        g.newConnectionHandler = { $0.cancel() }
        g.start(queue: queue)
        return g
    }

    /// Sends one lookup on a new stream. Call on `queue`.
    private func open(_ token: UInt64, on g: NWConnectionGroup) {
        guard let query = lookups[token]?.query else { return }
        guard let stream = NWConnection(from: g) else {
            finish(token, .failure(.unreachable("The server refused a new stream")))
            return
        }
        lookups[token]?.stream = stream
        stream.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { self?.finish(token, .failure(DNSUpstreamError(error))) }
        }
        stream.start(queue: queue)
        stream.send(content: DNSWire.framed(query), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] error in
            if let error { self?.finish(token, .failure(DNSUpstreamError(error))) }
        })
        receive(token, on: stream, framer: DNSStreamFramer())
    }

    private func receive(_ token: UInt64, on stream: NWConnection, framer: DNSStreamFramer) {
        stream.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self, let lookup = self.lookups[token] else { return }
            var framer = framer
            if let data, let message = framer.append(data).first {
                guard DNSWire.id(of: message) == 0 else { self.finish(token, .failure(.badResponse)); return }
                self.finish(token, .success(DNSWire.withID(lookup.originalID, message)))
            } else if complete || error != nil {
                self.finish(token, .failure(error.map { DNSUpstreamError($0) } ?? .unreachable("The server closed the stream")))
            } else {
                self.receive(token, on: stream, framer: framer)
            }
        }
    }

    /// Completes one lookup and closes its stream. Call on `queue`.
    private func finish(_ token: UInt64, _ result: Result<Data, DNSUpstreamError>) {
        guard let lookup = lookups.removeValue(forKey: token) else { return }
        lookup.stream?.stateUpdateHandler = nil
        lookup.stream?.cancel()
        lookup.completion(result)
    }

    /// Drops a broken connection and fails what was waiting on it. Call on `queue`.
    private func fail(_ g: NWConnectionGroup, _ error: DNSUpstreamError) {
        guard g === group else { return }
        // An address that never connected is skipped next time; a connection that closed after working is not.
        if !ready { addressIndex += 1 }
        group = nil
        ready = false
        g.stateUpdateHandler = nil
        g.cancel()
        failAll(error)
    }

    private func failAll(_ error: DNSUpstreamError) {
        for token in Array(lookups.keys) { finish(token, .failure(error)) }
    }
}

// MARK: - Plain DNS

/// One unencrypted lookup to a DNS server, over UDP or TCP.
enum PlainDNSExchange {
    static func run(_ query: Data, to server: NWEndpoint, overTCP: Bool, queue: DispatchQueue, timeout: TimeInterval,
                    completion: @escaping @Sendable (Data?) -> Void) {
        let connection = NWConnection(to: server, using: overTCP ? .tcp : .udp)
        let finished = OSAllocatedUnfairLock(initialState: false)
        let finish: @Sendable (Data?) -> Void = { response in
            guard finished.withLock({ done in defer { done = true }; return !done }) else { return }
            connection.cancel()
            completion(response)
        }
        connection.stateUpdateHandler = { state in
            if case .failed = state { finish(nil) }
        }
        connection.start(queue: queue)
        if overTCP {
            connection.send(content: DNSWire.framed(query), completion: .contentProcessed { if $0 != nil { finish(nil) } })
            receiveFramed(connection, framer: DNSStreamFramer(), finish: finish)
        } else {
            connection.send(content: query, completion: .contentProcessed { if $0 != nil { finish(nil) } })
            connection.receiveMessage { data, _, _, _ in finish(data) }
        }
        queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
    }

    private static func receiveFramed(_ connection: NWConnection, framer: DNSStreamFramer, finish: @escaping @Sendable (Data?) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
            var framer = framer
            if let data, let message = framer.append(data).first { finish(message); return }
            if complete || error != nil { finish(nil); return }
            receiveFramed(connection, framer: framer, finish: finish)
        }
    }
}
