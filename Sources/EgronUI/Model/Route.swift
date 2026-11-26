import SwiftUI

/// The app's sections. `AppModel.route` is the single source of truth for what the main window shows.
public enum Route: String, CaseIterable, Hashable, Identifiable, Sendable {
    case networkMonitor, traffic, map, rules, applications, profiles, blocklists, settings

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
        case .settings: "Settings"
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
        case .settings: "gearshape"
        }
    }

    /// Sidebar section: "Monitor" or "Firewall". Settings has none.
    public var section: String? {
        switch self {
        case .networkMonitor, .traffic, .map: "Monitor"
        case .rules, .applications, .profiles, .blocklists: "Firewall"
        case .settings: nil
        }
    }

    /// Placeholder for the toolbar search field, `nil` when the screen has no search.
    public var searchPrompt: String? {
        switch self {
        case .networkMonitor: "Apps, hosts, countries, ports…"
        case .rules: "Search rules"
        case .applications: "Search applications"
        case .blocklists: "Search lists"
        default: nil
        }
    }

    /// ⌘1…⌘7, in sidebar order. Settings uses the standard ⌘,.
    public var shortcutKey: KeyEquivalent? {
        switch self {
        case .networkMonitor: "1"; case .traffic: "2"; case .map: "3"; case .rules: "4"
        case .applications: "5"; case .profiles: "6"; case .blocklists: "7"; case .settings: nil
        }
    }

    public static let monitorRoutes: [Route] = [.networkMonitor, .traffic, .map]
    public static let firewallRoutes: [Route] = [.rules, .applications, .profiles, .blocklists]
}
