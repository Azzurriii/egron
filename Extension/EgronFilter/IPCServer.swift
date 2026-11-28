@preconcurrency import Foundation
import EgronCore
import os

/// XPC endpoint of the extension. One app connection at a time; events produced while no app is connected are
/// kept in a bounded buffer and delivered when it connects.
final class IPCServer: NSObject, NSXPCListenerDelegate, FilterProviderXPC, @unchecked Sendable {
    static let shared = IPCServer()
    private let log = Logger(subsystem: FilterIPC.extensionBundleID, category: "ipc")
    private let queue = DispatchQueue(label: "io.egron.filter.ipc")
    private var listener: NSXPCListener?
    private var connection: NSXPCConnection?
    private var buffer: [FilterIPC.Event] = []
    private var flushScheduled = false
    private static let bufferLimit = 5_000

    /// Set by the provider.
    var onConfiguration: (@Sendable (FilterConfiguration) -> Void)?
    var onEnabled: (@Sendable (Bool) -> Void)?
    var onResolve: (@Sendable (UUID, Bool, AlertDecision.Origin) -> Void)?
    var isEnabled: (@Sendable () -> Bool)?
    /// The alerts whose connections are still held, oldest first.
    var waitingAlerts: (@Sendable () -> [PendingAlert])?

    var hasClient: Bool { queue.sync { connection != nil } }

    func start() {
        guard let teamID = Self.teamID else {
            log.error("No team identifier in the extension's signature; IPC disabled")
            return
        }
        let listener = NSXPCListener(machServiceName: FilterIPC.machServiceName(teamID: teamID))
        listener.delegate = self
        // Only the Egron app, signed by the same team, may connect.
        listener.setConnectionCodeSigningRequirement(
            "anchor apple generic and identifier \"\(FilterIPC.appBundleID)\" and certificate leaf[subject.OU] = \"\(teamID)\"")
        listener.resume()
        self.listener = listener
    }

    /// Team identifier this extension is signed with.
    static let teamID: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: FilterProviderXPC.self)
        newConnection.exportedObject = self
        newConnection.remoteObjectInterface = NSXPCInterface(with: FilterAppXPC.self)
        let token = ObjectIdentifier(newConnection)
        let drop: @Sendable () -> Void = { [weak self] in
            guard let server = self else { return }
            server.queue.async { server.dropConnection(token) }
        }
        newConnection.invalidationHandler = drop
        newConnection.interruptionHandler = drop
        // The listener calls this on its own serial queue; hand the connection over synchronously.
        queue.sync {
            self.connection?.invalidate()
            self.connection = newConnection
        }
        newConnection.resume()
        return true
    }

    private func dropConnection(_ token: ObjectIdentifier) {
        if let current = connection, ObjectIdentifier(current) == token { connection = nil }
    }

    // MARK: Extension → app

    func send(_ event: FilterIPC.Event) {
        queue.async { [self] in
            if self.buffer.count >= Self.bufferLimit { self.buffer.removeFirst(self.buffer.count - Self.bufferLimit + 1) }
            self.buffer.append(event)
            guard !self.flushScheduled else { return }
            self.flushScheduled = true
            self.queue.asyncAfter(deadline: .now() + .milliseconds(200)) { self.flush() }
        }
    }

    private func flush() {
        flushScheduled = false
        guard let connection, !buffer.isEmpty, let data = FilterIPC.encode(buffer) else { return }
        guard let app = connection.remoteObjectProxyWithErrorHandler({ [log] error in
            log.error("deliver failed: \(error.localizedDescription, privacy: .public)")
        }) as? FilterAppXPC else { return }
        buffer.removeAll(keepingCapacity: true)
        app.deliver(events: data)
    }

    // MARK: App → extension

    func register(reply: @escaping @Sendable (Bool) -> Void) {
        reply(isEnabled?() ?? true)
        // Alerts already sent to an app that then quit or crashed were lost with it, and their connections are
        // still held. Send every waiting alert again so the app can ask; it ignores the ones it already has.
        // Read on this queue: a connection released after this point queues its "closed" event behind the alert.
        queue.async { [self] in
            buffer.append(contentsOf: (waitingAlerts?() ?? []).map { .alert($0) })
            flush()
        }
    }

    func apply(configuration: Data, reply: @escaping @Sendable (Bool) -> Void) {
        guard let config = FilterIPC.decode(FilterConfiguration.self, from: configuration) else { reply(false); return }
        onConfiguration?(config)
        reply(true)
    }

    func setEnabled(_ enabled: Bool, reply: @escaping @Sendable (Bool) -> Void) {
        onEnabled?(enabled)
        reply(true)
    }

    func resolve(alertID: String, allow: Bool, origin: String) {
        guard let id = UUID(uuidString: alertID) else { return }
        onResolve?(id, allow, AlertDecision.Origin(rawValue: origin) ?? .user)
    }
}
