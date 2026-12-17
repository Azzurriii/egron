@preconcurrency import Foundation
import AppKit
import ServiceManagement
import EgronCore
import EgronUI

/// The app owns the only command listener. Launchd starts the endpoint directory,
/// never a second instance of the app. Closing the app withdraws its endpoint.
final class CommandServer: NSObject {
    private var listener: NSXPCListener?
    private var delegate: CommandListener?
    private var directory: NSXPCConnection?

    func start(model: AppModel) {
        guard listener == nil, let peers = CLIPeers() else { return }
        let server = CommandListener(model: model)
        let listener = NSXPCListener.anonymous()
        listener.delegate = server
        listener.setConnectionCodeSigningRequirement(peers.toolRequirement)
        listener.resume()
        self.listener = listener
        delegate = server
        for name in [Notification.Name("EgronCLIInstalled"), NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(republish(_:)), name: name, object: nil)
        }
        publish()
    }

    @objc private func republish(_ notification: Notification) {
        publish()
    }

    private func publish() {
        guard directory == nil, let listener, let peers = CLIPeers(),
              SMAppService.agent(plistName: "EgronCLI.plist").status == .enabled else { return }
        let connection = peers.rendezvous()
        let id = ObjectIdentifier(connection)
        connection.invalidationHandler = { [weak self] in
            Task { @MainActor in
                guard let self, let current = self.directory, ObjectIdentifier(current) == id else { return }
                self.directory = nil
                try? await Task.sleep(for: .seconds(5))
                self.publish()
            }
        }
        connection.interruptionHandler = { [weak connection] in connection?.invalidate() }
        directory = connection
        connection.resume()
        let proxy = connection.remoteObjectProxyWithErrorHandler { [weak connection] _ in connection?.invalidate() }
        (proxy as? CLIRendezvousXPC)?.publish(listener.endpoint) {}
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        directory?.invalidate()
        directory = nil
        listener?.invalidate()
        listener = nil
        delegate = nil
    }
}

nonisolated private final class CommandListener: NSObject, NSXPCListenerDelegate {
    let model: AppModel
    init(model: AppModel) { self.model = model }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == geteuid() else { return false }
        let session = CommandSession(model: model)
        connection.exportedInterface = NSXPCInterface(with: CLIApplicationXPC.self)
        connection.exportedObject = session
        connection.invalidationHandler = { session.cancel() }
        connection.interruptionHandler = { session.cancel() }
        connection.resume()
        return true
    }
}

/// Accept one bounded request per signed client. Disconnecting during the
/// authentication prompt cancels the pending change.
nonisolated private final class CommandSession: NSObject, CLIApplicationXPC, @unchecked Sendable {
    let model: AppModel
    private let lock = NSLock()
    private var finished = false
    private var task: Task<Void, Never>?

    init(model: AppModel) { self.model = model }

    func cancel() {
        lock.withLock {
            finished = true
            task?.cancel()
        }
    }

    func perform(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        guard request.count <= CLIChange.maxBytes,
              let change = FilterIPC.decode(CLIChange.self, from: request) else {
            reply(Data())
            return
        }
        lock.withLock {
            guard !finished else { reply(Data()); return }
            finished = true
            task = Task { @MainActor [model] in
                let result = await model.performCommand(change)
                reply(FilterIPC.encode(result) ?? Data())
            }
        }
    }
}
