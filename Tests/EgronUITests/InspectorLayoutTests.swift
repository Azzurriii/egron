import SwiftUI
import Testing
import EgronCore
@testable import EgronUI

@MainActor
struct InspectorLayoutTests {
    @Test func inspectorAcceptsTheSameProposalsAcrossSelections() throws {
        _ = NSApplication.shared
        let model = T.model()
        let vm = MonitorViewModel()
        let connection = try #require(model.connections.first)
        for selection in [nil, connection.id] {
            model.selectedConnectionID = selection
            let host = NSHostingController(rootView: MonitorInspector(vm: vm).environment(model))
            for width in [0.0, 280, 300, 380] {
                let proposal = CGSize(width: width, height: 700)
                #expect(host.sizeThatFits(in: proposal) == proposal)
            }
        }
    }

    @Test func launchAndSwitchWithInspector() async throws {
        _ = NSApplication.shared
        let model = T.model()
        let group = try #require(model.defaultGroup)
        let rule = Rule(action: .allow, condition: RuleCondition(server: .domain("chat.example")), groupID: group.id)
        try #require(model.addRule(rule) != nil)
        model.started = true // Drive the loading transition without starting services.
        model.isLoaded = false
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "egron.monitor.showInspector"
        defaults.set(true, forKey: key)
        let host = NSHostingView(rootView: RootView().environment(model)
            .defaultAppStorage(defaults))
        // Exercise the real split view without ordering a window onto the CI runner's desktop.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }

        func settle() async throws {
            for _ in 0..<4 {
                try await Task.sleep(for: .milliseconds(20))
                window.updateConstraintsIfNeeded()
                window.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
            }
            if model.isLoaded { #expect(window.title == model.route.title) }
            #expect(window.contentMinSize.width <= 1100)
            #expect(host.frame.width == 1100)
        }
        try await settle()
        model.isLoaded = true
        try await settle()
        for shown in [false, true] {
            defaults.set(shown, forKey: key)
            try await settle()
            model.route = .rules
            try await settle()
            model.selectedRuleID = rule.id
            try await settle()
            model.selectedRuleID = nil
            model.route = .networkMonitor
            try await settle()
            #expect(defaults.bool(forKey: key) == shown)
        }
    }
}
