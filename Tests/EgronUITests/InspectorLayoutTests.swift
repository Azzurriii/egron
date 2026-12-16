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
        // Exercise the same split view through every transition without installing
        // app menus or window toolbars in the SwiftPM test process.
        let host = NSHostingController(rootView: RootView().environment(model)
            .defaultAppStorage(defaults))
        // The restored window size that triggered the macOS 27.0.1 constraint loop.
        let proposal = CGSize(width: 1100, height: 752)
        host.view.frame = CGRect(origin: .zero, size: proposal)

        func settle() async throws {
            for _ in 0..<4 {
                try await Task.sleep(for: .milliseconds(20))
                host.view.layoutSubtreeIfNeeded()
            }
            #expect(host.sizeThatFits(in: proposal).width == proposal.width)
            #expect(host.sizeThatFits(in: CGSize(width: 0, height: proposal.height)).width == proposal.width)
        }
        try await settle()
        model.isLoaded = true
        try await settle()
        #expect(model.monitorExpansionSeeded)
        for shown in [false, true] {
            defaults.set(shown, forKey: key)
            try await settle()
            model.route = .rules
            try await settle()
            #expect(model.rowCache?.rows.contains { $0.id == rule.id } == true)
            model.selectedRuleID = rule.id
            try await settle()
            model.selectedRuleID = nil
            for route in [Route.applications, .blocklists, .trackers, .map] {
                model.route = route
                try await settle()
            }
            model.route = .networkMonitor
            try await settle()
            #expect(defaults.bool(forKey: key) == shown)
        }
    }
}
