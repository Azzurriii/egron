import AppKit
@preconcurrency import NetworkExtension
import ServiceManagement
import SystemExtensions
import EgronCore
import EgronUI
import os

/// Removes Egron from this Mac.
///
/// The steps run in an order that leaves Egron working when the one the user must approve, deactivating the filter
/// extension, fails: only the extension's own saved state is gone by then, and the app sends it again when it
/// opens. After that come the network settings, the login item, the user's data and the app itself, and Egron quits.
/// The Pro license stays in the Keychain, so a reinstall does not use another activation.
final class Uninstaller: AppUninstaller {
    private unowned let model: AppModel
    private let log = Logger(subsystem: FilterIPC.appBundleID, category: "uninstall")
    private var running = false

    init(model: AppModel) { self.model = model }

    func uninstall(keepingData: Bool) async {
        guard !running else { return }
        running = true
        AppRuntime.shared.stopCommands()
        await model.stop()
        var notes: [String] = []
        if NetworkExtensionBackend.extensionIsEmbedded, NetworkExtensionBackend.extensionCodeRequirement != nil {
            await Self.removeExtensionState()
            if let folder = Self.extensionFolder, FileManager.default.fileExists(atPath: folder.path) {
                notes.append(String(localized: "The filter’s saved rules are still in \(folder.path). Only an administrator can delete that folder.", comment: "The value is a folder’s path."))
            }
            do {
                if try await SystemExtensionDeactivation().run() == .willCompleteAfterReboot {
                    notes.append(String(localized: "Restart your Mac to finish removing the filter extension."))
                }
            } catch {
                await failed(error)
                return
            }
            await Self.removeNetworkSettings(log: log)
        }
        do { try await SMAppService.mainApp.unregister() } catch { log.notice("login item: \(error.localizedDescription, privacy: .public)") }
        let commands = SMAppService.agent(plistName: "EgronCLI.plist")
        if commands.status == .enabled || commands.status == .requiresApproval {
            do { try await commands.unregister() }
            catch { notes.append(String(localized: "Remove the Egron command line agent in Login Items.")) }
        }
        let link = "/usr/local/bin/egron"
        let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/egron").path
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == tool {
            if unlink(link) != 0 {
                // Elevate only this constant command. rm without -r removes the link itself and
                // cannot delete a directory put there in its place.
                let script = NSAppleScript(source: """
                    do shell script "/bin/rm /usr/local/bin/egron" with administrator privileges
                    """)
                var details: NSDictionary?
                _ = script?.executeAndReturnError(&details)
            }
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == tool {
                notes.append(String(localized: "Remove the command line link at \(link)."))
            }
        }
        removeUserFiles(keepingData: keepingData)
        let app = Bundle.main.bundleURL
        if app.pathExtension == "app" {
            do {
                _ = try await NSWorkspace.shared.recycle([app])
            } catch {
                log.error("moving the app to the Trash failed: \(error.localizedDescription, privacy: .public)")
                notes.append(String(localized: "Drag Egron from \(app.deletingLastPathComponent().path) to the Trash."))
            }
        }
        if !keepingData { removePreferences() }
        if !notes.isEmpty { Self.show(String(localized: "Egron was uninstalled"), notes.joined(separator: "\n\n")) }
        NSApp.terminateFromTask()
    }

    /// Nothing else was removed: Egron opens again, which sends the extension its saved state back.
    private func failed(_ error: Error) async {
        log.error("deactivation failed: \(error.localizedDescription, privacy: .public)")
        let message = (error as? OSSystemExtensionError)?.code == .unsupportedParentBundleLocation
            ? String(localized: "Open Egron from the Applications folder and uninstall it from there.")
            : String(localized: "Egron could not remove its filter extension (\(error.localizedDescription)). Egron is still installed.")
        Self.show(String(localized: "Egron was not uninstalled"), message)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
        } catch {
            log.error("reopening failed: \(error.localizedDescription, privacy: .public)")
        }
        NSApp.terminateFromTask()
    }

    private static func show(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }

    // MARK: - Steps

    /// The extension's folder, which only it (as root) can delete. Anyone can see whether it exists.
    private nonisolated static var extensionFolder: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .localDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent(FilterIPC.extensionBundleID, isDirectory: true)
    }

    /// Asks the extension to delete its folder. Returns false when it did not answer in time, as when it is not
    /// running.
    @discardableResult
    private nonisolated static func removeExtensionState(timeout: TimeInterval = 5) async -> Bool {
        guard let name = NetworkExtensionBackend.machServiceName,
              let requirement = NetworkExtensionBackend.extensionCodeRequirement else { return false }
        let connection = NSXPCConnection(machServiceName: name, options: [])
        connection.remoteObjectInterface = NSXPCInterface(with: FilterProviderXPC.self)
        // The extension sends its buffered events to the newest connection.
        connection.exportedInterface = NSXPCInterface(with: FilterAppXPC.self)
        connection.exportedObject = IgnoredEvents()
        connection.setCodeSigningRequirement(requirement)
        connection.resume()
        defer { connection.invalidate() }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let pending = OSAllocatedUnfairLock<CheckedContinuation<Bool, Never>?>(initialState: continuation)
            let finish: @Sendable (Bool) -> Void = { removed in pending.withLock { $0.take() }?.resume(returning: removed) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(false) }
            guard let provider = connection.remoteObjectProxyWithErrorHandler({ _ in finish(false) }) as? FilterProviderXPC
            else { finish(false); return }
            provider.removeSavedState(reply: finish)
        }
    }

    /// Removes Egron's DNS proxy and content filter from System Settings › Network, where macOS may leave them
    /// after the extension is gone.
    private nonisolated static func removeNetworkSettings(log: Logger) async {
        let dns = NEDNSProxyManager.shared()
        do {
            try await dns.loadFromPreferences()
            if dns.providerProtocol != nil { try await dns.removeFromPreferences() }
        } catch {
            log.notice("DNS proxy setting: \(error.localizedDescription, privacy: .public)")
        }
        let filter = NEFilterManager.shared()
        do {
            try await filter.loadFromPreferences()
            if filter.providerConfiguration != nil { try await filter.removeFromPreferences() }
        } catch {
            log.notice("filter setting: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Clears the preferences and deletes their file, which macOS otherwise leaves behind as an empty plist.
    private func removePreferences() {
        let id = Bundle.main.bundleIdentifier ?? FilterIPC.appBundleID
        UserDefaults.standard.removePersistentDomain(forName: id)
        UserDefaults.standard.synchronize()
        guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        try? FileManager.default.removeItem(at: library.appendingPathComponent("Preferences/\(id).plist"))
    }

    /// Moves the rules, history and downloaded databases to the Trash unless they are kept, and deletes caches.
    private func removeUserFiles(keepingData: Bool) {
        let files = FileManager.default
        let id = Bundle.main.bundleIdentifier ?? FilterIPC.appBundleID
        if !keepingData {
            let data = Store.defaultURL().deletingLastPathComponent()
            if files.fileExists(atPath: data.path) {
                do { try files.trashItem(at: data, resultingItemURL: nil) } catch {
                    log.error("moving data to the Trash failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        guard let library = files.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        let caches = [
            "Caches/\(id)", "Caches/\(id).sparkle", "HTTPStorages/\(id)", "HTTPStorages/\(id).binarycookies",
        ]
        for path in caches { try? files.removeItem(at: library.appendingPathComponent(path)) }
    }
}

/// Takes the events the extension delivers while the uninstaller is connected, and drops them.
private nonisolated final class IgnoredEvents: NSObject, FilterAppXPC {
    func deliver(events: Data) {}
}

/// Deactivates the filter extension. macOS asks the user for an administrator password first.
private final class SystemExtensionDeactivation: NSObject, OSSystemExtensionRequestDelegate, @unchecked Sendable {
    private let pending = OSAllocatedUnfairLock<CheckedContinuation<OSSystemExtensionRequest.Result, Error>?>(initialState: nil)

    /// A filter extension that is not installed counts as removed.
    func run() async throws -> OSSystemExtensionRequest.Result {
        do {
            return try await withCheckedThrowingContinuation { continuation in
                pending.withLock { $0 = continuation }
                let request = OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: FilterIPC.extensionBundleID,
                                                                           queue: .global())
                request.delegate = self
                OSSystemExtensionManager.shared.submitRequest(request)
            }
        } catch let error as OSSystemExtensionError where error.code == .extensionNotFound {
            return .completed
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                             withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .cancel
    }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {}

    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        pending.withLock { $0.take() }?.resume(returning: result)
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        pending.withLock { $0.take() }?.resume(throwing: error)
    }
}
