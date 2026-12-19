import Foundation

/// Only changes cross the command channel. File arguments are read by the client.
public enum CLIChange: Codable, Sendable {
    case mode(OperatingMode)
    case activateProfile(String)
    case addRule(Rule)
    case removeRule(UUID)
    case setRuleEnabled(UUID, Bool)
    case importRules(Data)
    case setBlocklistEnabled(UUID, Bool)

    /// JSON represents the archive's bytes as base64. Allow space for the enclosing command.
    public static let maxBytes = (RulesArchive.maxBytes * 4 / 3) + 1024
}

public struct CLIReply: Codable, Sendable {
    public let code: Int32
    public let message: String

    public init(_ code: Int32, _ message: String) {
        self.code = code
        self.message = message
    }
}

#if os(macOS)
/// A per-user launch agent advertises the running app's listener. It never receives
/// command data, opens the database, or launches the GUI.
@objc public protocol CLIRendezvousXPC {
    func publish(_ endpoint: NSXPCListenerEndpoint, reply: @escaping @Sendable () -> Void)
    func lookup(reply: @escaping @Sendable (NSXPCListenerEndpoint?) -> Void)
}

@objc public protocol CLIApplicationXPC {
    func perform(_ request: Data, reply: @escaping @Sendable (Data) -> Void)
}

public struct CLIPeers: Sendable {
    public let appRequirement: String
    public let toolRequirement: String
    public let serviceName: String

    public init?() {
        guard let team = LicenseEdition.signingTeamID else { return nil }
        let app = FilterIPC.appBundleID
        guard app.hasSuffix(".app") else { return nil }
        let tool = String(app.dropLast(4)) + ".cli"
        func requirement(_ identifier: String) -> String {
            "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
        }
        appRequirement = requirement(app)
        toolRequirement = requirement(tool)
        serviceName = tool + ".rendezvous"
    }

    public func rendezvous() -> NSXPCConnection {
        let connection = NSXPCConnection(machServiceName: serviceName)
        connection.setCodeSigningRequirement(toolRequirement)
        connection.remoteObjectInterface = NSXPCInterface(with: CLIRendezvousXPC.self)
        return connection
    }
}
#endif
