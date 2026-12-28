import AppKit
import Darwin
import ServiceManagement
import SwiftUI

struct CommandLineToolInstaller: View {
    @State private var message = ""
    @State private var showingResult = false
    @State private var needsApproval = false

    var body: some View {
        Button("Install Command Line Tool") { install() }
            .alert("Command Line Tool", isPresented: $showingResult) {
                if needsApproval {
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                }
                Button("OK", role: .cancel) {}
            } message: {
                Text(message)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if needsApproval && SMAppService.agent(plistName: "EgronCLI.plist").status == .enabled {
                    didRegister()
                }
            }
    }

    /// This build includes the tool.
    static var isBundled: Bool {
        let bundle = Bundle.main.bundleURL
        return bundle.pathExtension == "app"
            && FileManager.default.isExecutableFile(atPath: bundle.appendingPathComponent("Contents/MacOS/egron").path)
            && FileManager.default.fileExists(atPath: bundle.appendingPathComponent("Contents/Library/LaunchAgents/EgronCLI.plist").path)
    }

    /// Whether setup offers the tool: bundled, and its background item is not enabled yet.
    static var isOffered: Bool {
        isBundled && SMAppService.agent(plistName: "EgronCLI.plist").status != .enabled
    }

    private func install() {
        needsApproval = false
        defer { showingResult = true }
        let bundle = Bundle.main.bundleURL
        guard Self.isBundled else {
            message = String(localized: "This build does not include the command line tool.")
            return
        }
        guard bundle.path == "/Applications/Egron.app" else {
            message = String(localized: "Move Egron to /Applications/Egron.app and open it there before installing the tool.")
            return
        }
        do {
            try Self.linkTool()
        } catch {
            message = [String(localized: "Could not link /usr/local/bin/egron."), error.localizedText].sentenceJoined
            return
        }

        let agent = SMAppService.agent(plistName: "EgronCLI.plist")
        do {
            // An agent that was never registered often reports .notFound rather than .notRegistered.
            if agent.status == .notRegistered || agent.status == .notFound { try agent.register() }
            switch agent.status {
            case .enabled:
                didRegister()
                message = String(localized: "Installed /usr/local/bin/egron. Run egron --help in Terminal.")
            case .requiresApproval:
                needsApproval = true
                message = String(localized: "Installed /usr/local/bin/egron. To make changes, allow Egron to run in the background in Login Items.")
            default:
                message = String(localized: "Installed /usr/local/bin/egron for reading only. The background item is unavailable.")
            }
        } catch {
            message = [String(localized: "Installed /usr/local/bin/egron for reading only. Could not register the background item."), error.localizedText].sentenceJoined
        }
    }

    private func didRegister() {
        needsApproval = false
        NotificationCenter.default.post(name: Notification.Name("EgronCLIInstalled"), object: nil)
    }

    private static func linkTool() throws {
        let manager = FileManager.default
        let source = "/Applications/Egron.app/Contents/MacOS/egron"
        let link = "/usr/local/bin/egron"
        if (try? manager.destinationOfSymbolicLink(atPath: link)) == source { return }
        if symlink(source, link) == 0 { return }
        let failure = errno
        guard failure == EACCES || failure == EPERM || failure == ENOENT else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure))
        }

        // Elevate only this constant command. Give ln the parent directory and omit -f
        // so even a conflicting directory or dangling symlink cannot be replaced.
        let script = NSAppleScript(source: """
            do shell script "/bin/mkdir -p /usr/local/bin && /bin/ln -s /Applications/Egron.app/Contents/MacOS/egron /usr/local/bin/" with administrator privileges
            """)
        var details: NSDictionary?
        _ = script?.executeAndReturnError(&details)
        guard (try? manager.destinationOfSymbolicLink(atPath: link)) == source else {
            let reason = details?["NSAppleScriptErrorMessage"] as? String ?? String(localized: "Check the permissions for /usr/local/bin.")
            throw NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteNoPermission.rawValue,
                          userInfo: [NSLocalizedDescriptionKey: reason])
        }
    }
}
