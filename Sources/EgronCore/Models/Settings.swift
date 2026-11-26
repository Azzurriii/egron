import Foundation

/// User preferences, persisted as one JSON value in the store.
public struct AppSettings: Sendable, Codable, Hashable {
    public var showMenuBarIcon: Bool = true
    public var launchAtLogin: Bool = false
    /// Show the floating alert panel for new connections in Alert mode.
    public var showAlerts: Bool = true
    public var playAlertSound: Bool = false
    /// Days of connection history to keep.
    public var historyRetentionDays: Int = 90
    public var switchProfilesAutomatically: Bool = true
    /// Show approximate locations from the offline GeoIP table.
    public var showLocations: Bool = true
    public var defaultAlertScope: AlertDecision.ServerScope = .domain
    public var defaultAlertRemember: AlertDecision.Remember = .forever
    /// Monitoring-only mode sees addresses, not names. When on, Egron asks the system resolver for the host name
    /// of each new remote address (a reverse DNS query to your configured DNS server). Off by default.
    public var resolveHostNames: Bool = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case showMenuBarIcon, launchAtLogin, showAlerts, playAlertSound, historyRetentionDays
        case switchProfilesAutomatically, showLocations, defaultAlertScope, defaultAlertRemember, resolveHostNames
    }

    /// Tolerant decoding: keys added in later versions fall back to their defaults.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? showMenuBarIcon
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? launchAtLogin
        showAlerts = try c.decodeIfPresent(Bool.self, forKey: .showAlerts) ?? showAlerts
        playAlertSound = try c.decodeIfPresent(Bool.self, forKey: .playAlertSound) ?? playAlertSound
        historyRetentionDays = try c.decodeIfPresent(Int.self, forKey: .historyRetentionDays) ?? historyRetentionDays
        switchProfilesAutomatically = try c.decodeIfPresent(Bool.self, forKey: .switchProfilesAutomatically) ?? switchProfilesAutomatically
        showLocations = try c.decodeIfPresent(Bool.self, forKey: .showLocations) ?? showLocations
        defaultAlertScope = try c.decodeIfPresent(AlertDecision.ServerScope.self, forKey: .defaultAlertScope) ?? defaultAlertScope
        defaultAlertRemember = try c.decodeIfPresent(AlertDecision.Remember.self, forKey: .defaultAlertRemember) ?? defaultAlertRemember
        resolveHostNames = try c.decodeIfPresent(Bool.self, forKey: .resolveHostNames) ?? resolveHostNames
    }
}
