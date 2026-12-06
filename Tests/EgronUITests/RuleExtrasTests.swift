import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor struct RuleExtrasTests {
    @Test func aPassRuleAddsTheServerAndApplicationToGroups() {
        let m = AppModel.preview
        let group = RuleGroup(name: "My Rules")
        m.groups = [group]
        // No profile, so the group needs no enabling in one.
        m.profiles = []
        let hosts = m.addHostGroup(name: "Seen")
        let apps = m.addAppGroup(name: "Talkers")
        m.rules = [Rule(action: .pass, condition: RuleCondition(direction: .both), groupID: group.id,
                        extras: RuleExtras(hostGroupID: hosts.id, appGroupID: apps.id))]
        let app = AppIdentity(name: "curl", path: "/usr/bin/curl", signing: .apple)
        let out = Connection(app: app, endpoint: Endpoint(host: "api.example.com", ip: "203.0.113.5", port: 443, transport: .tcp),
                             direction: .outgoing, verdict: Verdict(action: .allow, source: .modeDefault(.silentAllow), reason: ""))
        m.runExtras(for: out)
        #expect(m.hostGroups.first?.entries == ["api.example.com"])
        #expect(m.appGroups.first?.contains(app) == true)
        // An incoming caller's name is not trusted: its address is added.
        let incoming = Connection(app: app, endpoint: Endpoint(host: "evil.example", ip: "198.51.100.9", port: 50000, transport: .tcp),
                                  direction: .incoming, verdict: out.verdict)
        m.runExtras(for: incoming)
        #expect(m.hostGroups.first?.entries == ["api.example.com", "198.51.100.9"])
    }
}
