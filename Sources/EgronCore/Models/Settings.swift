import Foundation

/// User preferences, persisted as one JSON value in the store.
public struct AppSettings: Sendable, Codable, Hashable {
    public var showMenuBarIcon: Bool = true
    /// The menu bar item shows live traffic details (speed, graph or both) instead of the Egron icon. On by default.
    public var showNetworkSpeed: Bool = true
    /// With details shown: the upload and download rates. At least one of rates and graph is drawn.
    public var menuBarShowsRates: Bool = true
    /// With details shown: the graph of the last 30 seconds.
    public var menuBarShowsGraph: Bool = true
    /// With details shown: the filter mode symbol (Alert, Silent Allow, Silent Deny).
    public var menuBarShowsMode: Bool = true
    /// Stream by default; settings saved with details on before this option existed keep Lines, the earlier look.
    public var menuBarGraphShape: MenuBarGraphShape = .stream
    /// Keep the Dock icon even with no window open. It also shows while a window is open, or the menu bar icon is hidden.
    public var showDockIcon: Bool = false
    public var launchAtLogin: Bool = false
    public var showAlerts: Bool = true
    public var playAlertSound: Bool = false
    public var historyRetentionDays: Int = 90
    public var switchProfilesAutomatically: Bool = true
    public var showLocations: Bool = true
    public var defaultAlertScope: AlertDecision.ServerScope = .domain
    public var defaultAlertRemember: AlertDecision.Remember = .forever
    /// Monitoring-only mode sees addresses, not names. When on, Egron resolves the host name of each new remote address with a reverse DNS query to the configured DNS server. Off by default.
    public var resolveHostNames: Bool = false
    /// Incoming connections no rule decides are allowed from the local network.
    public var allowIncomingFromLocalNetwork: Bool = true
    /// Fetch the new DB-IP City Lite release each month. Only applies once the user downloaded it. Off by default.
    public var updateCityDatabaseMonthly: Bool = false
    /// Where "You" is drawn on the map. Region by default, which needs no permission and contacts nothing.
    public var homeLocationSource: HomeLocationSource = .region
    /// The spot the user chose with Set My Location Here; used while `homeLocationSource` is `.pinned`.
    public var pinnedHomeLocation: GeoPoint?
    /// ⌘Q and Quit in the menu bar panel ask before quitting.
    public var askBeforeQuitting: Bool = true
    /// Lookups go to an encrypted DNS server through the filter extension's DNS proxy. Off by default.
    public var encryptedDNS = EncryptedDNSSettings()

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case showMenuBarIcon, showNetworkSpeed, menuBarShowsRates, menuBarShowsGraph, menuBarShowsMode, menuBarGraphShape, showDockIcon, launchAtLogin, showAlerts, playAlertSound, historyRetentionDays
        case switchProfilesAutomatically, showLocations, defaultAlertScope, defaultAlertRemember, resolveHostNames
        case allowIncomingFromLocalNetwork, updateCityDatabaseMonthly, homeLocationSource, pinnedHomeLocation
        case askBeforeQuitting, encryptedDNS
    }

    /// Tolerant decoding: keys added in later versions fall back to their defaults.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? showMenuBarIcon
        showNetworkSpeed = try c.decodeIfPresent(Bool.self, forKey: .showNetworkSpeed) ?? showNetworkSpeed
        menuBarShowsRates = try c.decodeIfPresent(Bool.self, forKey: .menuBarShowsRates) ?? menuBarShowsRates
        menuBarShowsGraph = try c.decodeIfPresent(Bool.self, forKey: .menuBarShowsGraph) ?? menuBarShowsGraph
        menuBarShowsMode = try c.decodeIfPresent(Bool.self, forKey: .menuBarShowsMode) ?? menuBarShowsMode
        // Details already on before graph shapes existed keep Lines, the look they had.
        menuBarGraphShape = (try? c.decodeIfPresent(MenuBarGraphShape.self, forKey: .menuBarGraphShape))
            ?? (c.contains(.showNetworkSpeed) && showNetworkSpeed ? .lines : menuBarGraphShape)
        showDockIcon = try c.decodeIfPresent(Bool.self, forKey: .showDockIcon) ?? showDockIcon
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? launchAtLogin
        showAlerts = try c.decodeIfPresent(Bool.self, forKey: .showAlerts) ?? showAlerts
        playAlertSound = try c.decodeIfPresent(Bool.self, forKey: .playAlertSound) ?? playAlertSound
        historyRetentionDays = try c.decodeIfPresent(Int.self, forKey: .historyRetentionDays) ?? historyRetentionDays
        switchProfilesAutomatically = try c.decodeIfPresent(Bool.self, forKey: .switchProfilesAutomatically) ?? switchProfilesAutomatically
        showLocations = try c.decodeIfPresent(Bool.self, forKey: .showLocations) ?? showLocations
        defaultAlertScope = try c.decodeIfPresent(AlertDecision.ServerScope.self, forKey: .defaultAlertScope) ?? defaultAlertScope
        defaultAlertRemember = (try? c.decodeIfPresent(AlertDecision.Remember.self, forKey: .defaultAlertRemember)) ?? defaultAlertRemember
        resolveHostNames = try c.decodeIfPresent(Bool.self, forKey: .resolveHostNames) ?? resolveHostNames
        allowIncomingFromLocalNetwork = try c.decodeIfPresent(Bool.self, forKey: .allowIncomingFromLocalNetwork) ?? allowIncomingFromLocalNetwork
        updateCityDatabaseMonthly = try c.decodeIfPresent(Bool.self, forKey: .updateCityDatabaseMonthly) ?? updateCityDatabaseMonthly
        // A value written by a later version that this one does not know falls back to the region.
        homeLocationSource = (try? c.decodeIfPresent(HomeLocationSource.self, forKey: .homeLocationSource)) ?? homeLocationSource
        pinnedHomeLocation = try c.decodeIfPresent(GeoPoint.self, forKey: .pinnedHomeLocation)
        askBeforeQuitting = try c.decodeIfPresent(Bool.self, forKey: .askBeforeQuitting) ?? askBeforeQuitting
        encryptedDNS = (try? c.decodeIfPresent(EncryptedDNSSettings.self, forKey: .encryptedDNS)) ?? encryptedDNS
    }
}

/// How the menu bar item draws the last 30 seconds of traffic.
public enum MenuBarGraphShape: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    /// Upload over download, each its own trace.
    case lines
    /// Upload above a center line, download below it, as filled areas.
    case stream
    /// Columns of total traffic over the full height, download at the bottom and upload on top.
    case bars

    public var id: String { rawValue }
    public var title: String {
        switch self { case .lines: "Lines"; case .stream: "Stream"; case .bars: "Bars" }
    }
}
