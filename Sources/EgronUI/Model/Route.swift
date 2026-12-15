import SwiftUI

/// The app's sections. `AppModel.route` decides what the main window shows.
public enum Route: String, CaseIterable, Hashable, Identifiable, Sendable {
    case networkMonitor, traffic, map, rules, applications, profiles, blocklists, trackers

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .networkMonitor: "Network Monitor"
        case .traffic: "Traffic"
        case .map: "Map"
        case .rules: "Rules"
        case .applications: "Applications"
        case .profiles: "Profiles"
        case .blocklists: "Blocklists"
        case .trackers: "Trackers"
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
        case .networkMonitor, .traffic, .map, .trackers: "Monitor"
        case .rules, .applications, .profiles, .blocklists: "Firewall"
        }
    }

    public var searchPrompt: String? {
        switch self {
        case .networkMonitor: "Apps, hosts, countries, ports…"
        case .rules: "Search rules"
        case .applications: "Search applications"
        case .blocklists: "Search lists"
        case .trackers: "Apps, companies, hosts"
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
