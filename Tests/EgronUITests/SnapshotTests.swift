import AppKit
import SwiftUI
import Testing
import EgronCore
@testable import EgronUI

/// Optional visual smoke test: renders the shell and every screen offscreen to PNG files.
/// Runs only when `EGRON_SNAPSHOT_DIR` is set (no screen-recording permission needed):
///   EGRON_SNAPSHOT_DIR=/tmp/egron-shots swift test --filter Snapshot
@MainActor
@Suite("Snapshots") struct SnapshotTests {
    static func render<V: View>(_ view: V, size: CGSize, appearance: NSAppearance.Name, to url: URL) throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = host
        window.layoutIfNeeded()
        for _ in 0..<8 { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    @Test func renderScreens() throws {
        guard let dir = ProcessInfo.processInfo.environment["EGRON_SNAPSHOT_DIR"] else { return }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for (scheme, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            for route in Route.allCases {
                let m = AppModel.preview
                m.route = route
                try Self.render(RootView().environment(m), size: CGSize(width: 1280, height: 800), appearance: scheme, to: out.appendingPathComponent("root-\(route.rawValue)-\(name).png"))
            }
            let m = AppModel.preview
            try Self.render(MenuBarPanel().environment(m).padding(), size: CGSize(width: MenuBarMetrics.width + 40, height: MenuBarMetrics.height + 40), appearance: scheme, to: out.appendingPathComponent("menubar-\(name).png"))
            let busy = T.model()
            busy.status = .active
            busy.liveInRate = 184_000; busy.liveOutRate = 2_400_000
            busy.appRates = [T.slack.id: 2_400_000, T.browser.id: 180_000]
            try Self.render(MenuBarPanel().environment(busy).padding(), size: CGSize(width: MenuBarMetrics.width + 40, height: MenuBarMetrics.height + 40), appearance: scheme, to: out.appendingPathComponent("menubar-busy-\(name).png"))
            try Self.render(ConnectionAlertView().environment(m).padding(30), size: CGSize(width: 620, height: 300), appearance: scheme, to: out.appendingPathComponent("alert-\(name).png"))
        }
    }

    /// Screens at the detail widths of the 1100 minimum window (868) and the 1280 default (1048); the inspector takes about 300 of it.
    @Test func renderTablesAtInspectorWidths() throws {
        guard let dir = ProcessInfo.processInfo.environment["EGRON_SNAPSHOT_DIR"] else { return }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let m = T.model()
        let group = m.defaultGroup!.id
        _ = m.addRule(Rule(action: .allow, condition: RuleCondition(app: .app(AppRef(name: T.slack.name, bundleID: T.slack.bundleID)), server: .domain("chat.example")), groupID: group))
        _ = m.addRule(Rule(action: .deny, condition: RuleCondition(server: .domain("tracker.example"), port: .range(8000, 8100)), groupID: group))
        for width in [868.0, 1048.0] {
            let size = CGSize(width: width, height: 360)
            let tag = Int(width)
            try Self.render(NetworkMonitorScreen().environment(m), size: size, appearance: .aqua, to: out.appendingPathComponent("table-monitor-\(tag).png"))
            try Self.render(ApplicationsScreen().environment(m), size: size, appearance: .aqua, to: out.appendingPathComponent("table-applications-\(tag).png"))
            try Self.render(RulesScreen().environment(m), size: CGSize(width: width, height: 360), appearance: .aqua, to: out.appendingPathComponent("table-rules-\(tag).png"))
        }
    }

    /// Renders every screen against a copy of a real Egron database, so layouts can be checked with real data:
    ///   EGRON_SNAPSHOT_DIR=/tmp/shots EGRON_SNAPSHOT_DB=/path/to/copy.sqlite EGRON_RESOURCES=/path/to/Resources swift test --filter Snapshot
    @Test func renderScreensWithRecordedData() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["EGRON_SNAPSHOT_DIR"], let db = env["EGRON_SNAPSHOT_DB"] else { return }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let model = AppModel(store: try Store(location: .file(URL(fileURLWithPath: db))), evaluator: CachedRuleEvaluator())
        if let resources = env["EGRON_RESOURCES"] {
            let map = URL(fileURLWithPath: resources).appendingPathComponent("Map/ne_110m_admin_0_countries.geojson")
            model.worldMap = (try? WorldMap(url: map)) ?? .empty
        }
        await model.load()
        model.selectedConnectionID = model.connections.first?.id
        model.selectedCountryCode = model.connections.compactMap { $0.endpoint.geo?.countryCode }.first { $0 != "LAN" }
        let size = CGSize(width: 1056, height: 740)
        for (scheme, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            try Self.render(NetworkMonitorScreen().environment(model), size: size, appearance: scheme, to: out.appendingPathComponent("data-monitor-\(name).png"))
            try Self.render(TrafficScreen().environment(model), size: size, appearance: scheme, to: out.appendingPathComponent("data-traffic-\(name).png"))
            try Self.render(MapScreen().environment(model), size: size, appearance: scheme, to: out.appendingPathComponent("data-map-\(name).png"))
            try Self.render(RulesScreen().environment(model), size: size, appearance: scheme, to: out.appendingPathComponent("data-rules-\(name).png"))
            try Self.render(ApplicationsScreen().environment(model), size: size, appearance: scheme, to: out.appendingPathComponent("data-applications-\(name).png"))
            try Self.render(ProfilesScreen().environment(model), size: size, appearance: scheme, to: out.appendingPathComponent("data-profiles-\(name).png"))
            try Self.render(BlocklistsScreen().environment(model), size: size, appearance: scheme, to: out.appendingPathComponent("data-blocklists-\(name).png"))
            try Self.render(SettingsScreen().environment(model), size: size, appearance: scheme, to: out.appendingPathComponent("data-settings-\(name).png"))
            try Self.render(MenuBarPanel().environment(model).padding(), size: CGSize(width: MenuBarMetrics.width + 40, height: MenuBarMetrics.height + 40), appearance: scheme, to: out.appendingPathComponent("data-menubar-\(name).png"))
        }
    }
}
