#if os(macOS)
@preconcurrency import Foundation
import EgronCore

/// The launch agent holds a Mach endpoint only for the lifetime of the publisher's
/// connection. Even a stale or substituted endpoint must pass the client's app check.
final class CommandDirectory: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var publisher: ObjectIdentifier?
    private var endpoint: NSXPCListenerEndpoint?

    func serve() -> Never {
        guard let peers = CLIPeers() else { exit(1) }
        let listener = NSXPCListener(machServiceName: peers.serviceName)
        listener.setConnectionCodeSigningRequirement("(\(peers.appRequirement)) or (\(peers.toolRequirement))")
        listener.delegate = self
        listener.resume()
        withExtendedLifetime((self, listener)) { dispatchMain() }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == geteuid() else { return false }
        let owner = ObjectIdentifier(connection)
        let session = DirectorySession(directory: self, owner: owner)
        connection.exportedInterface = NSXPCInterface(with: CLIRendezvousXPC.self)
        connection.exportedObject = session
        let drop: @Sendable () -> Void = { [weak self] in
            self?.lock.withLock {
                if self?.publisher == owner { self?.publisher = nil; self?.endpoint = nil }
            }
        }
        connection.invalidationHandler = drop
        connection.interruptionHandler = drop
        connection.resume()
        return true
    }

    private final class DirectorySession: NSObject, CLIRendezvousXPC {
        let directory: CommandDirectory
        let owner: ObjectIdentifier

        init(directory: CommandDirectory, owner: ObjectIdentifier) {
            self.directory = directory
            self.owner = owner
        }

        func publish(_ endpoint: NSXPCListenerEndpoint, reply: @escaping @Sendable () -> Void) {
            directory.lock.withLock {
                directory.publisher = owner
                directory.endpoint = endpoint
            }
            reply()
        }

        func lookup(reply: @escaping @Sendable (NSXPCListenerEndpoint?) -> Void) {
            reply(directory.lock.withLock { directory.endpoint })
        }
    }
}

enum CommandTransport {
    // The lock protects both fields. Only the first completion takes ownership
    // of the connection and continuation. XPC callbacks can reenter finish.
    private final class PendingCommand: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<CLIReply, Never>?
        private var connection: NSXPCConnection?

        init(_ continuation: CheckedContinuation<CLIReply, Never>) {
            self.continuation = continuation
        }

        func attach(_ app: NSXPCConnection) -> Bool {
            lock.withLock {
                guard continuation != nil, connection == nil else { return false }
                connection = app
                return true
            }
        }

        func finish(_ result: CLIReply) {
            let (waiting, app) = lock.withLock { (continuation.take(), connection.take()) }
            app?.invalidate()
            waiting?.resume(returning: result)
        }
    }

    static func send(_ change: CLIChange) async -> CLIReply {
        let unavailable = CLIReply(4, "Start Egron to make changes.")
        guard let peers = CLIPeers() else { return CLIReply(1, "Use the signed command line tool included in Egron.") }
        guard let data = FilterIPC.encode(change), data.count <= CLIChange.maxBytes else {
            return CLIReply(1, "The command is too large.")
        }
        let directory = peers.rendezvous()
        directory.resume()
        defer { directory.invalidate() }
        let setup = CLIReply(1, "Cannot reach the command service. Install the tool in Egron Settings and allow its login item.")
        return await withCheckedContinuation { continuation in
            let pending = PendingCommand(continuation)
            let unknown = CLIReply(1, "The command was interrupted. Check the saved state before trying again.")
            DispatchQueue.global().asyncAfter(deadline: .now() + 90) { pending.finish(unknown) }
            guard let proxy = directory.remoteObjectProxyWithErrorHandler({ _ in pending.finish(setup) }) as? CLIRendezvousXPC else {
                pending.finish(setup)
                return
            }
            proxy.lookup { endpoint in
                guard let endpoint else { pending.finish(unavailable); return }
                let app = NSXPCConnection(listenerEndpoint: endpoint)
                app.setCodeSigningRequirement(peers.appRequirement)
                app.remoteObjectInterface = NSXPCInterface(with: CLIApplicationXPC.self)
                app.resume()
                guard pending.attach(app) else { app.invalidate(); return }
                guard let service = app.remoteObjectProxyWithErrorHandler({ _ in pending.finish(unknown) }) as? CLIApplicationXPC else {
                    pending.finish(unknown)
                    return
                }
                service.perform(data) { response in
                    guard response.count <= 64 * 1024, let result = FilterIPC.decode(CLIReply.self, from: response),
                          [0, 1, 3].contains(result.code) else { pending.finish(unknown); return }
                    pending.finish(result)
                }
            }
        }
    }
}
#endif
