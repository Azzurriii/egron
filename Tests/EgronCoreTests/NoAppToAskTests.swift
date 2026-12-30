import Foundation
import Testing
@testable import EgronCore

/// Alert mode with no app connected to show the alert: the filter extension takes `verdictWithoutApp`.
@Suite("No app to ask") struct NoAppToAskTests {
    typealias F = Fx

    static let resolver = AppIdentity(name: "mDNSResponder", path: "/usr/sbin/mDNSResponder", signing: .apple)
    static let outgoing = ConnectionRequest(app: F.node, host: "example.org", ip: "93.184.216.34", port: 443, transport: .tcp,
                                            direction: .outgoing)

    @Test func allowsByDefault() {
        let verdict = FilterConfiguration(mode: .alert).verdictWithoutApp(for: F.node, direction: .outgoing)
        #expect(verdict.action == .allow)
        #expect(verdict.source == .modeDefault(.alert))
        #expect(verdict.reason == VerdictReason.egronNotRunning.rawValue)
    }

    @Test func deniesWhenSwitchedOn() {
        let verdict = FilterConfiguration(mode: .alert, denyWhenNoAppToAsk: true).verdictWithoutApp(for: F.node, direction: .outgoing)
        #expect(verdict.action == .deny)
        #expect(verdict.source == .modeDefault(.alert))
        #expect(verdict.reason == VerdictReason.egronNotRunningDenied.rawValue)
    }

    @Test func explicitAskRuleReportsWhyItWasDenied() {
        let rule = F.rule(.ask)
        let configuration = FilterConfiguration(rules: [rule], groups: [F.group], denyWhenNoAppToAsk: true)
        let match = RuleEngine(configuration, countryOf: nil).evaluate(Self.outgoing)
        #expect(match.source == .rule(rule.id))
        #expect(match.action == .ask)
        let verdict = configuration.verdictWithoutApp(for: Self.outgoing.app, direction: Self.outgoing.direction)
        #expect(verdict.action == .deny)
        #expect(verdict.reason == "Denied because Egron was not running to ask")
    }

    /// No Apple Services rule here: lookups must work without it.
    @Test func systemResolverStaysAllowed() {
        let configuration = FilterConfiguration(mode: .alert, denyWhenNoAppToAsk: true)
        let lookup = ConnectionRequest(app: Self.resolver, host: nil, ip: "192.0.2.53", port: 53, transport: .udp, direction: .outgoing)
        #expect(RuleEngine(configuration, countryOf: nil).evaluate(lookup).action == .ask)
        #expect(configuration.verdictWithoutApp(for: Self.resolver, direction: .outgoing).action == .allow)
        #expect(configuration.verdictWithoutApp(for: Self.resolver, direction: .incoming).action == .deny)
        let impostor = AppIdentity(name: "mDNSResponder", path: "/usr/sbin/mDNSResponder", signing: .adHoc)
        #expect(configuration.verdictWithoutApp(for: impostor, direction: .outgoing).action == .deny)
    }

    /// An ask rule also asks in the silent modes, where the setting does not apply.
    @Test func onlyAlertModeDenies() {
        for mode in [OperatingMode.silentAllow, .silentDeny] {
            let configuration = FilterConfiguration(mode: mode, denyWhenNoAppToAsk: true)
            #expect(configuration.verdictWithoutApp(for: F.node, direction: .outgoing).action == .allow)
        }
    }

    /// The setting only replaces the answer nobody can give. What the engine decides stays the same.
    @Test func engineVerdictsAreNotAffected() {
        for deny in [false, true] {
            let ask = RuleEngine(FilterConfiguration(groups: [F.group], mode: .alert, denyWhenNoAppToAsk: deny), countryOf: nil)
            #expect(ask.evaluate(Self.outgoing).action == .ask)
            let allow = RuleEngine(FilterConfiguration(groups: [F.group], mode: .silentAllow, denyWhenNoAppToAsk: deny), countryOf: nil)
            #expect(allow.evaluate(Self.outgoing).action == .allow)
        }
    }

    @Test func olderSavedConfigurationsAllow() throws {
        var json = try JSONSerialization.jsonObject(with: FilterIPC.encode(FilterConfiguration(mode: .alert))!) as! [String: Any]
        #expect(json["denyWhenNoAppToAsk"] as? Bool == false)
        json["denyWhenNoAppToAsk"] = nil
        let decoded = try #require(FilterIPC.decode(FilterConfiguration.self, from: try JSONSerialization.data(withJSONObject: json)))
        #expect(!decoded.denyWhenNoAppToAsk)
        #expect(decoded.verdictWithoutApp(for: F.node, direction: .outgoing).action == .allow)
        let on = FilterConfiguration(denyWhenNoAppToAsk: true)
        #expect(FilterIPC.decode(FilterConfiguration.self, from: FilterIPC.encode(on)!)?.denyWhenNoAppToAsk == true)
    }

    @Test func olderSettingsDecode() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"showAlerts":false}"#.utf8))
        #expect(!settings.denyWhenNoAppToAsk)
        var changed = AppSettings()
        changed.denyWhenNoAppToAsk = true
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(changed)).denyWhenNoAppToAsk)
    }

    @Test func switchingAlertsOffKeepsAllowing() {
        var settings = AppSettings()
        settings.denyWhenNoAppToAsk = true
        #expect(settings.deniesWhenNoAppToAsk)
        settings.showAlerts = false
        #expect(!settings.deniesWhenNoAppToAsk)
    }
}
