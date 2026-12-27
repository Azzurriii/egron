import SwiftUI

/// The app's sections. `AppModel.route` decides what the main window shows.
public enum Route: String, CaseIterable, Hashable, Identifiable, Sendable {
    case networkMonitor, traffic, map, rules, applications, profiles, blocklists, trackers

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .networkMonitor: String(localized: "Network Monitor")
        case .traffic: String(localized: "Traffic")
        case .map: String(localized: "Map")
        case .rules: String(localized: "Rules")
        case .applications: String(localized: "Applications")
        case .profiles: String(localized: "Profiles")
        case .blocklists: String(localized: "Blocklists")
        case .trackers: String(localized: "Trackers")
        }
    }

    public var symbolName: String {
        switch self {
        case .networkMonitor: "waveform.path.ecg"
        case .traffic: "chart.bar.xaxis"
        case .map: "globe.americas"
        case .rules: "list.bullet.rectangle"
        case .applications: "square.grid.2x2"
        case .profiles: "person.crop.circle"
        case .blocklists: "shield.lefthalf.filled"
        case .trackers: "eye.trianglebadge.exclamationmark"
        }
    }

    public var section: String {
        switch self {
        case .networkMonitor, .traffic, .map, .trackers: String(localized: "Monitor")
        case .rules, .applications, .profiles, .blocklists: String(localized: "Firewall")
        }
    }

    public var searchPrompt: String? {
        switch self {
        case .networkMonitor: String(localized: "Apps, hosts, countries, ports…")
        case .rules: String(localized: "Search rules")
        case .applications: String(localized: "Search applications")
        case .blocklists: String(localized: "Search lists")
        case .trackers: String(localized: "Apps, companies, hosts")
        default: nil
        }
    }

    public var shortcutKey: KeyEquivalent? {
        switch self {
        case .networkMonitor: "1"; case .traffic: "2"; case .map: "3"; case .rules: "4"
        case .applications: "5"; case .profiles: "6"; case .blocklists: "7"; case .trackers: "8"
        }
    }

    public static let monitorRoutes: [Route] = [.networkMonitor, .traffic, .map, .trackers]
    public static let firewallRoutes: [Route] = [.rules, .applications, .profiles, .blocklists]
}

/// A selectable sidebar row: a screen, or a rule group nested under Rules.
enum SidebarItem: Hashable {
    case route(Route)
    case ruleGroup(UUID)
}
