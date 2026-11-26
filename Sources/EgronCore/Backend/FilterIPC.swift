import Foundation

/// The wire contract between the app and the filter system extension. Both sides are built from this file.
///
/// Transport is XPC over the extension's Mach service. Payloads are JSON-encoded Swift values carried as `Data`,
/// so nothing received is ever executed or unarchived as an object graph. The extension only accepts clients
/// signed by the same team with the app's bundle identifier.
public enum FilterIPC {
    public static let appBundleID = "io.egron.app"
    public static let extensionBundleID = "io.egron.app.filter"
    /// Mach service names of system extensions must be prefixed with an app group of the extension.
    /// How long the extension holds a connection for an answer before it denies it.
    public static let alertTimeout: TimeInterval = 120

    public static func machServiceName(teamID: String) -> String { "\(teamID).\(appBundleID).filter" }

    /// Something the extension tells the app.
    public enum Event: Sendable, Codable {
        case opened(Connection)
        case traffic(id: String, bytesSent: UInt64, bytesReceived: UInt64, at: Date)
        case closed(id: String, at: Date)
        case sample(app: AppIdentity, bytesIn: UInt64, bytesOut: UInt64, at: Date)
        case alert(PendingAlert)
        /// The held connection of this alert was released (answered, decided by a new rule, or timed out).
        case alertClosed(id: UUID)
    }

    public static func encode<T: Encodable>(_ value: T) -> Data? { try? JSONEncoder().encode(value) }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? { try? JSONDecoder().decode(type, from: data) }
}

/// Implemented by the extension, called by the app.
@objc public protocol FilterProviderXPC {
    /// Handshake. Replies with whether filtering is currently enabled.
    func register(reply: @escaping @Sendable (Bool) -> Void)
    /// JSON `FilterConfiguration`. The extension swaps its rule engine atomically and persists the configuration,
    /// so rules keep applying when the app is not running.
    func apply(configuration: Data, reply: @escaping @Sendable (Bool) -> Void)
    func setEnabled(_ enabled: Bool, reply: @escaping @Sendable (Bool) -> Void)
    /// Answers a held connection. `alertID` is `PendingAlert.id.uuidString`; `origin` is `AlertDecision.Origin`'s
    /// raw value (who decided: the user, or Egron because nobody could be asked).
    func resolve(alertID: String, allow: Bool, origin: String)
}

/// Implemented by the app, called by the extension.
@objc public protocol FilterAppXPC {
    /// JSON `[FilterIPC.Event]`, batched.
    func deliver(events: Data)
}
