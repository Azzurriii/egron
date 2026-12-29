@preconcurrency import Foundation
import AppKit
import os
import ServiceManagement
import EgronCore
import EgronUI

/// The app owns the only command listener. Launchd starts the endpoint directory,
/// never a second instance of the app. Closing the app withdraws its endpoint.
final class CommandServer: NSObject {
    private var listener: NSXPCListener?
    private var delegate: CommandListener?
    private var directory: NSXPCConnection?

    func start(model: AppModel) async {
        guard listener == nil, let peers = CLIPeers() else { return }
        let server = CommandListener(model: model)
        let listener = NSXPCListener.anonymous()
        listener.delegate = server
        listener.setConnectionCodeSigningRequirement(peers.toolRequirement)
        listener.resume()
        self.listener = listener
        delegate = server
        if agentIsEnabled { await Self.restartAgent(named: peers.serviceName) }
        for name in [Notification.Name("EgronCLIInstalled"), NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(republish(_:)), name: name, object: nil)
        }
        publish()
    }

    private var agentIsEnabled: Bool { SMAppService.agent(plistName: "EgronCLI.plist").status == .enabled }

    /// An update leaves the previous version's agent running. Once that version's files are deleted, macOS rejects its
    /// signature, so every launch replaces it with the one in this app.
    private nonisolated static func restartAgent(named label: String) async {
        let log = Logger(subsystem: FilterIPC.appBundleID, category: "commands")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["kickstart", "-k", "gui/\(getuid())/\(label)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { finished in
                if finished.terminationStatus != 0 {
                    log.error("restarting the command line agent failed: \(finished.terminationStatus, privacy: .public)")
                }
                continuation.resume()
            }
            do { try process.run() } catch {
                log.error("launchctl did not start: \(error.localizedDescription, privacy: .public)")
                process.terminationHandler = nil
                continuation.resume()
            }
        }
    }

    /// XPC calls error handlers on its own queue. Written inside `publish`, the closure would be isolated to the main
    /// actor and trap there.
    private nonisolated static func invalidate(_ connection: NSXPCConnection) -> (any Error) -> Void {
        { [weak connection] _ in connection?.invalidate() }
    }

    @objc private func republish(_ notification: Notification) {
        publish()
    }

    private func publish() {
        guard directory == nil, let listener, let peers = CLIPeers(), agentIsEnabled else { return }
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
        let proxy = connection.remoteObjectProxyWithErrorHandler(Self.invalidate(connection))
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
