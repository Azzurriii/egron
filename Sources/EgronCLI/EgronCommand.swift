import Foundation
import EgronCore
#if os(macOS)
import AppKit
#endif

@main
struct EgronCommand {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        #if os(macOS)
        if args == ["--serve-rendezvous"] { CommandDirectory().serve() }
        #endif
        Task { @MainActor in
            let output = await CLI().run(args)
            let handle = output.code == 0 ? FileHandle.standardOutput : FileHandle.standardError
            do { try handle.write(contentsOf: output.data) }
            catch { exit(1) }
            exit(output.code)
        }
        dispatchMain()
    }
}

struct Output {
    var code: Int32 = 0
    var data: Data

    static func json<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value) + Data([10])
    }

    static func render<T: Encodable>(_ value: T, json: Bool, text: @autoclosure () -> String) throws -> Output {
        if json { return Output(data: try Self.json(value)) }
        let string = text()
        return Output(data: string.isEmpty ? Data() : Data((string + "\n").utf8))
    }

    static func reply(_ result: CLIReply, json: Bool) -> Output {
        let data = json ? (try? Self.json(result)) : nil
        return Output(code: result.code, data: data ?? Data((clean(result.message) + "\n").utf8))
    }
}

/// Keep names, reasons and errors from injecting terminal control sequences.
func clean(_ text: String) -> String {
    text.components(separatedBy: .controlCharacters).joined(separator: " ")
}

@MainActor
struct CLI {
    var storeURL = Store.defaultURL()
    var canExport: () -> Bool = {
        #if os(macOS)
        return !LicenseEdition.isOfficialBuild() || KeychainLicenseVault().load() != nil
        #else
        return false
        #endif
    }
    var appRunning: () -> Bool = {
        #if os(macOS)
        return !NSRunningApplication.runningApplications(withBundleIdentifier: FilterIPC.appBundleID).isEmpty
        #else
        return false
        #endif
    }
    var send: (CLIChange) async -> CLIReply = { change in
        #if os(macOS)
        return await CommandTransport.send(change)
        #else
        return CLIReply(4, "Start Egron to make changes.")
        #endif
    }

    func run(_ args: [String]) async -> Output {
        let arguments: Arguments
        do { arguments = try Arguments(args) }
        catch { return .reply(CLIReply(2, error.localizedDescription), json: args.contains("--json")) }
        do { return try await execute(arguments.command, json: arguments.json) }
        catch {
            let message = (error as? SQLiteError)?.message ?? error.localizedDescription
            return .reply(CLIReply(1, message), json: arguments.json)
        }
    }

    private func execute(_ command: Command, json: Bool) async throws -> Output {
        switch command {
        case .help:
            return try .render(["help": Arguments.help], json: json, text: Arguments.help)
        case .history(let since, let format):
            if format != nil && !canExport() {
                return .reply(CLIReply(1, "Traffic export requires Egron Pro."), json: json)
            }
            let rows = try await Store.readHistory(at: storeURL, since: since)
            return try Output.history(rows, format: format, json: json)
        case .addRule, .importRules, .change:
            guard appRunning() else { return .reply(CLIReply(4, "Start Egron to make changes."), json: json) }
            let request = try await change(for: command)
            return .reply(await send(request), json: json)
        case .exportRules where !canExport():
            return .reply(CLIReply(1, "Rules export requires Egron Pro."), json: json)
        default:
            let now = Date()
            let saved = try await Store.readConfiguration(at: storeURL, now: now)
            return try Output.policy(command, saved: saved, json: json, now: now)
        }
    }

    private func change(for command: Command) async throws -> CLIChange {
        switch command {
        case .change(let request): return request
        case .importRules(let file):
            let url = URL(fileURLWithPath: file).resolvingSymlinksInPath()
            let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard properties.isRegularFile == true else { throw CommandError("Choose a regular rules archive file.") }
            #if os(macOS)
            guard (try url.resourceValues(forKeys: [.volumeIsLocalKey])).volumeIsLocal == true else {
                throw CommandError("Choose a rules archive on this Mac.")
            }
            #endif
            guard (properties.fileSize ?? 0) <= RulesArchive.maxBytes else { throw RulesArchive.ImportError.tooLarge }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: RulesArchive.maxBytes + 1) ?? Data()
            guard data.count <= RulesArchive.maxBytes else { throw RulesArchive.ImportError.tooLarge }
            return .importRules(data)
        case .addRule(let options):
            let groupID: UUID
            if let group = options.group {
                groupID = group
            } else {
                let groups = try await Store.readConfiguration(at: storeURL).configuration.groups
                guard let group = groups.first(where: { $0.name == "My Rules" }) ?? groups.first else {
                    throw CommandError("Create a rule group in Egron first.")
                }
                groupID = group.id
            }
            var matcher = AppMatcher.any
            if let name = options.app {
                guard let identity = AppLookup.installed(name, offline: false) else { throw CommandError("Cannot locate the application on disk.") }
                matcher = .app(identity.ref())
            }
            let condition = RuleCondition(app: matcher, server: options.server, port: options.port.map(PortMatcher.single) ?? .any,
                                          transport: options.transport == nil ? .any : (options.transport == .udp ? .udp : .tcp),
                                          direction: options.direction == .incoming ? .incoming : .outgoing)
            return .addRule(Rule(action: options.action, condition: condition, groupID: groupID))
        default: throw CommandError("Expected a change.")
        }
    }
}

struct CommandError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum AppLookup {
    /// Match rules by the same validated identity the app uses for an executable,
    /// never by treating a claimed bundle identifier as a verified signature.
    @MainActor static func installed(_ name: String, offline: Bool) -> AppIdentity? {
        #if os(macOS)
        let url: URL
        if name.hasPrefix("/") {
            url = URL(fileURLWithPath: name)
        } else if let bundle = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) {
            url = bundle
        } else { return nil }
        guard (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else { return nil }
        let binary = (Bundle(url: url)?.executableURL ?? url).resolvingSymlinksInPath()
        guard let properties = try? binary.resourceValues(forKeys: [.isRegularFileKey, .volumeIsLocalKey]),
              properties.isRegularFile == true, properties.volumeIsLocal == true,
              FileManager.default.isExecutableFile(atPath: binary.path) else { return nil }
        let app = offline ? AppIdentityResolver.offlineIdentity(executablePath: binary.path)
                          : AppIdentityResolver().identity(executablePath: binary.path)
        guard name.hasPrefix("/") || app.bundleID == name || app.helperBundleID == name else { return nil }
        return app
        #else
        return nil
        #endif
    }

    @MainActor static func resolve(_ name: String, recorded: [AppIdentity]) throws -> (app: AppIdentity, origin: String) {
        if let app = installed(name, offline: true) { return (app, "disk") }
        let candidates = recorded.filter { $0.path == name || $0.bundleID == name || $0.helperBundleID == name }
        guard candidates.count == 1, let app = candidates.first else {
            throw CommandError("No unique installed or recorded application matches. Supply an executable path.")
        }
        return (app, "history")
    }
}
