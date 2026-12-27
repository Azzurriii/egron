import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor
struct FirewallImportModelTests {
    @Test func refreshPreservesLocalRulesAndLastGoodPolicy() throws {
        let model = AppModel.preview
        let policy = try FirewallImport.parse(Data(#"{"rules":[{"process":"any","remote-hosts":"a.example","action":"deny"}],"denied-remote-domains":["example.net"]}"#.utf8))
        let local = try #require(model.importFirewall(policy, name: "Rules"))
        let url = try #require(URL(string: "https://example.org/list.lsrules"))
        let group = try #require(model.importFirewall(policy, name: "Rules", subscription: url))
        let remoteRule = try #require(model.rules(in: group).first)
        let original = model.rules
        let lists = model.blocklists
        #expect(original.count == 2 && lists.count == 2 && local.id != group.id)
        #expect(model.activeProfile?.enabledGroupIDs.contains(group.id) == true)
        model.toggleRule(remoteRule.id)
        model.moveRule(remoteRule.id, toGroup: local.id)
        model.moveRule(original[0].id, toGroup: group.id)
        #expect(!model.deleteRule(remoteRule.id))
        #expect(model.rules == original)
        let now = try #require(group.subscription?.updatedAt)
        model.applyRefresh(.failure(URLError(.timedOut)), to: group.id, at: now)
        let failed = try #require(model.group(id: group.id)?.subscription)
        #expect(failed.lastError != nil && failed.updatedAt == now)
        #expect(!failed.isDue(at: now.addingTimeInterval(3599)) && failed.isDue(at: now.addingTimeInterval(3600)))
        let partial = try FirewallImport.parse(Data(#"{"rules":[{"process":"any","remote":"any"},{"via":"helper"}]}"#.utf8))
        model.applyRefresh(.success(partial), to: group.id, at: now)
        #expect(model.rules == original && model.blocklists == lists)
        model.setGroupEnabled(group.id, false)
        let update = try FirewallImport.parse(Data(#"{"denied-remote-hosts":["new.example"]}"#.utf8))
        model.applyRefresh(.success(update), to: group.id, at: now.addingTimeInterval(1))
        let current = try #require(model.group(id: group.id))
        #expect(!current.isEnabled && current.subscription?.lastError == nil)
        #expect(current.subscription?.isDue(at: now.addingTimeInterval(3601)) == false)
        #expect(model.rules == [original[0]] && model.blocklists[0] == lists[0])
        let request = ConnectionRequest(app: T.slack, host: "new.example", ip: nil, port: 443)
        #expect(RuleEngine(model.engineConfiguration, countryOf: nil).evaluate(request).action != .deny)
        model.setGroupEnabled(group.id, true)
        #expect(RuleEngine(model.engineConfiguration, countryOf: nil).evaluate(request).action == .deny)
        #expect(model.deleteGroup(group.id))
        #expect(model.blocklists == [lists[0]])
    }
}
