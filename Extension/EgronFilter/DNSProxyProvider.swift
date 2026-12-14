import Foundation
@preconcurrency import NetworkExtension
import Network
import EgronCore
import os

/// The DNS proxy behind encrypted DNS.
///
/// While the app has it enabled, macOS hands it every DNS lookup to port 53, from any process and to any server.
/// `DNSRelay` answers each one: through the encrypted DNS server, or the network's server for exceptions.
/// - Without a configuration from the app every lookup fails, so nothing goes out unencrypted by mistake.
/// - When the encrypted server cannot be reached the lookup fails, or goes to the network's DNS if the user chose that.
/// - Lookups of this process (relayed to the network's DNS server) are refused, so they can never loop back. The
///   encrypted DNS clients never send one: DNS over TLS and QUIC connect to the server's addresses, and DNS over
///   HTTPS looks the server's name up through the server itself (`DoHClient`).
final class DNSProxyProvider: NEDNSProxyProvider, @unchecked Sendable {
    private let log = Logger(subsystem: FilterIPC.extensionBundleID, category: "dns-proxy")
    private let identities = AppIdentityResolver()

    override func startProxy(options: [String: Any]? = nil, completionHandler: @escaping (Error?) -> Void) {
        _ = DNSRelay.shared
        completionHandler(nil)
    }

    override func stopProxy(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        // The proxy's own lookups to the network's DNS server must never come back to it: that would loop forever.
        if Self.pid(of: flow) == getpid() { return false }
        let app = identity(of: flow)
        if let udp = flow as? NEAppProxyUDPFlow {
            udp.open(withLocalFlowEndpoint: nil) { [weak self] error in
                if let error { self?.log.error("UDP flow failed to open: \(error.localizedDescription, privacy: .public)"); return }
                self?.readDatagrams(udp, app: app)
            }
            return true
        }
        if let tcp = flow as? NEAppProxyTCPFlow {
            tcp.open(withLocalFlowEndpoint: nil) { [weak self] error in
                if let error { self?.log.error("TCP flow failed to open: \(error.localizedDescription, privacy: .public)"); return }
                self?.readStream(tcp, app: app, framer: DNSStreamFramer())
            }
            return true
        }
        return false
    }

    private func readDatagrams(_ flow: NEAppProxyUDPFlow, app: AppIdentity?) {
        flow.readDatagrams { [weak self] datagrams, error in
            guard let self, error == nil, let datagrams, !datagrams.isEmpty else {
                flow.closeReadWithError(nil)
                flow.closeWriteWithError(nil)
                return
            }
            for (query, server) in datagrams {
                DNSRelay.shared.answer(query, from: DNSRelay.Source(server: server, app: app, overTCP: false)) { response in
                    guard let response else { return }
                    // An answer the sender cannot take over UDP makes it ask again over TCP.
                    let reply = DNSWire.question(in: query).map { DNSWire.fittingUDP(response, query: query, $0) } ?? response
                    flow.writeDatagrams([(reply, server)]) { _ in }
                }
            }
            self.readDatagrams(flow, app: app)
        }
    }

    private func readStream(_ flow: NEAppProxyTCPFlow, app: AppIdentity?, framer: DNSStreamFramer, answers: PendingAnswers = PendingAnswers()) {
        flow.readData { [weak self] data, error in
            guard let self, error == nil, let data else {
                flow.closeReadWithError(nil)
                flow.closeWriteWithError(nil)
                return
            }
            // The client finished sending; it may still wait for answers to what it sent.
            if data.isEmpty {
                flow.closeReadWithError(nil)
                if answers.finishReading() { flow.closeWriteWithError(nil) }
                return
            }
            var framer = framer
            for query in framer.append(data) {
                answers.begin()
                DNSRelay.shared.answer(query, from: DNSRelay.Source(server: flow.remoteFlowEndpoint, app: app, overTCP: true)) { response in
                    let done: @Sendable () -> Void = { if answers.end() { flow.closeWriteWithError(nil) } }
                    guard let response else { done(); return }
                    flow.write(DNSWire.framed(response)) { _ in done() }
                }
            }
            self.readStream(flow, app: app, framer: framer, answers: answers)
        }
    }

    /// The answers a TCP flow still has to write, so its write side closes only after the last one.
    final class PendingAnswers: @unchecked Sendable {
        private let lock = NSLock()
        private var outstanding = 0
        private var readingFinished = false

        func begin() { lock.withLock { outstanding += 1 } }
        /// Returns whether the write side can close now.
        func end() -> Bool { lock.withLock { outstanding -= 1; return readingFinished && outstanding == 0 } }
        /// Returns whether the write side can close now.
        func finishReading() -> Bool { lock.withLock { readingFinished = true; return outstanding == 0 } }
    }

    private static func auditToken(of flow: NEAppProxyFlow) -> audit_token_t? {
        guard let data = flow.metaData.sourceAppAuditToken, data.count == MemoryLayout<audit_token_t>.size else { return nil }
        return data.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }
    }

    private static func pid(of flow: NEAppProxyFlow) -> pid_t? {
        auditToken(of: flow).map(audit_token_to_pid)
    }

    /// The process that made the lookup, identified by the running code its audit token names.
    private func identity(of flow: NEAppProxyFlow) -> AppIdentity? {
        guard let token = Self.auditToken(of: flow) else { return nil }
        let pid = audit_token_to_pid(token)
        guard pid > 0 else { return nil }
        return identities.identity(auditToken: token, fallbackName: "pid \(pid)")
    }
}
