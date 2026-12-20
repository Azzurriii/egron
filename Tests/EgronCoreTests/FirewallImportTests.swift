import Foundation
import Testing
@testable import EgronCore

struct FirewallImportTests {
    @Test func littleSnitch() throws {
        let result = try FirewallImport.parse(Data(#"""
        {"rules":[
          {"process":"identifier.TEAM/com.example.App","action":"deny","disabled":true,"notes":"test",
           "direction":"incoming","protocol":"6","ports":"80, 443-445","priority":"high",
           "remote-hosts":["a.example","b.example"]},
          {"process":"any","remote-domains":"Example.org.","protocol":"udp","action":"allow"},
          {"process":"/usr/bin/curl","remote-addresses":"192.0.2.1, 2001:db8::/32"},
          {"process":"any","remote":"local-net"},
          {"process":"any","remote":"any","protocol":"1"}
        ],"denied-remote-domains":["example.net"],"denied-remote-hosts":["test.example"],
          "denied-remote-addresses":["192.0.2.0/24","::1"]}
        """#.utf8))
        #expect(result.skipped.isEmpty)
        #expect(result.items.count == 14)
        let first = try #require(result.items.first)
        #expect(first.priority && !first.enabled && first.notes == "test" && first.action == .deny)
        #expect(first.condition.app == .app(AppRef(name: "com.example.App", bundleID: "com.example.App", teamID: "TEAM")))
        #expect(first.condition.direction == .incoming && first.condition.transport == .tcp)
        #expect(first.condition.port == .single(80))
        #expect(result.items[3].condition.port == .range(443, 445))
        #expect(result.items[3].condition.server == .host("b.example"))
        #expect(result.items[4].condition == RuleCondition(server: .domain("example.org"), transport: .udp))
        #expect(result.items[5].condition.app == .app(AppRef(name: "curl", path: "/usr/bin/curl", identifyBy: .path)))
        #expect(result.items[6].condition.server == .cidr(try #require(CIDR("2001:db8::/32"))))
        #expect(result.items[7...12].allSatisfy { $0.change != nil && $0.condition.server != .any })
        #expect(result.items.last?.condition == RuleCondition(transport: .icmp))
        #expect(result.items.last?.action == .ask)
        #expect(Set(result.entries.map(\.value)) == ["*.example.net", "test.example", "192.0.2.0/24", "::1"])
    }

    @Test func unsupportedConditionsNeverBecomeWildcards() throws {
        let result = try FirewallImport.parse(Data(#"""
        {"rules":[{"process":"any","remote":"multicast"},{"process":"any","remote":"broadcast"},
          {"process":"any","remote":"bonjour"},{"process":"any","remote":"bpf"},
          {"via":"/usr/bin/curl","remote":"any"},{"process":"any","via":"helper","remote":"any"},
          {"process":"any","remote":"any","ports":"80,65536"},
          {"process":"any","remote":"any","protocol":"sctp"},
          {"process":"any","remote":"any","direction":"invalid"},
          {"process":"any","remote":"any","future-condition":true},
          {"process":"any","remote":"any","remote-hosts":"a.example"},
          {"process":"any","remote-domains":[]},{"process":"identifier./app","remote":"any"}]}
        """#.utf8))
        #expect(result.isEmpty)
        #expect(result.skipped.count == 13)
        #expect(result.skipped[4].contains("via"))
    }

    @Test func luLu() throws {
        let data = Data(#"""
        {"chat":[
          {"path":"/Applications/Chat","csInfo":{"signatureIdentifier":"com.example.chat","signatureSigner":3,
           "signatureAuthorities":["Developer ID Application: Example (TEAM123)"]},
           "endpointAddr":"chat.example","endpointPort":"443","action":1,"isEndpointAddrRegex":0},
          {"path":"*","endpointAddr":"192.0.2.1","endpointPort":"*","action":0,"isDisabled":1},
          {"path":"/bin/tool","endpointHost":"example.org","endpointPort":"53","action":0},
          {"expiration":"2026-01-01"},{"isEndpointAddrRegex":1},{"pid":123}]}
        """#.utf8)
        let result = try FirewallImport.parse(data)
        #expect(result.items.count == 3)
        #expect(result.skipped.count == 3)
        #expect(result.items[0].action == .allow && result.items[0].condition.port == .single(443))
        #expect(result.items[0].condition.app == .app(AppRef(name: "com.example.chat", bundleID: "com.example.chat", teamID: "TEAM123")))
        #expect(result.items[1].condition.server.phrase == "192.0.2.1" && !result.items[1].enabled)
        #expect(result.items[2].condition.server == .host("example.org") && result.items[2].action == .deny)
        #expect(throws: RulesArchive.ImportError.self) { try FirewallImport.parse(data, littleSnitchOnly: true) }
    }

    @Test func signatureResolutionAndPinnedBuilds() throws {
        let data = Data(#"{"rules":[{"process":"/bin/tool","remote":"any"}]}"#.utf8)
        for signing in [CodeSigning.apple, .developer("Developer", team: "TEAM"), .init(kind: .adHoc, cdhash: "123")] {
            let app = AppIdentity(name: "Tool", bundleID: "example.tool", path: "/bin/tool", signing: signing)
            let policy = try FirewallImport.parse(data) { path in
                #expect(path == app.path)
                return app.ref()
            }
            let item = try #require(policy.items.first)
            #expect(item.change != nil)
            #expect(item.condition.app == .app(app.ref()))
        }
    }

    @Test func luLuEndpointTypesAndChildProcesses() throws {
        let policy = try FirewallImport.parse(Data(#"""
        {"tool":[
          {"path":"/bin/tool","endpointAddr":"192.0.2.0/24","endpointPort":"*","isEndpointAddrRegex":2,"action":0},
          {"path":"/bin/tool","endpointAddr":"*","endpointPort":"*","scope":2,"action":1},
          {"path":"/bin/tool","endpointAddr":"*","endpointPort":"*","isEndpointAddrRegex":3,"action":1}
        ]}
        """#.utf8))
        #expect(policy.items.first?.condition.server.phrase == "192.0.2.0/24")
        #expect(policy.items.last?.change?.contains("Child processes") == true)
        #expect(policy.skipped.count == 1)
    }

    @Test func refusesInsecureSubscriptionsAndOversizedExpansion() async throws {
        for text in ["http://example.org/list.lsrules", "https://user:password@example.org/list.lsrules"] {
            let url = try #require(URL(string: text))
            await #expect(throws: BlocklistDownload.Failure.notHTTPS) { try await BlocklistDownload.ruleGroup(url) }
        }
        let hosts = Array(repeating: "a.example", count: 201)
        let ports = (1...100).map(String.init).joined(separator: ",")
        let row: [String: Any] = ["process": "any", "remote-hosts": hosts, "ports": ports]
        let data = try JSONSerialization.data(withJSONObject: ["rules": [row]])
        #expect(throws: RulesArchive.ImportError.tooLarge) { try FirewallImport.parse(data) }
    }

    @Test func roundTrip() throws {
        let g = RuleGroup(name: "Rules")
        let ref = AppRef(name: "com.example.chat", bundleID: "com.example.chat", teamID: "TEAM")
        let rules = [
            Rule(notes: "HTTPS", action: .deny, condition: RuleCondition(app: .app(ref), server: .domain("example.net"),
                 port: .range(443, 445), transport: .tcp, direction: .incoming), isEnabled: false, groupID: g.id, isPriority: true),
            Rule(action: .ask, condition: RuleCondition(server: .host("a.example")), groupID: g.id),
            Rule(action: .allow, condition: RuleCondition(), groupID: g.id),
            Rule(action: .allow, condition: RuleCondition(app: .appleServices), groupID: g.id),
            Rule(action: .deny, condition: RuleCondition(), lifetime: .untilRestart, groupID: g.id)
        ]
        let export = try LittleSnitchExport(rules: rules, groups: [g])
        #expect(export.skipped.count == 2)
        let result = try FirewallImport.parse(export.data)
        #expect(result.items.count == 3 && result.skipped.isEmpty)
        for (i, item) in result.items.enumerated() {
            var copy = item.rule(in: g.id, at: rules[i].createdAt, order: 0)
            copy.id = rules[i].id
            #expect(copy == rules[i])
        }
    }

    @Test func subscriptionPersistsButCannotBeImportedFromArchive() async throws {
        let store = try Store(location: .memory)
        var g = RuleGroup(name: "Rules")
        g.subscription = RuleSubscription(url: try #require(URL(string: "https://example.org/list.lsrules")), at: Fx.t0)
        let list = Blocklist(name: g.name, source: .ruleGroup(g.id), entries: [try #require(BlocklistEntry("a.example"))])
        try await store.saveFirewall(group: g, rules: [Rule(action: .ask, condition: RuleCondition(), groupID: g.id)], blocklist: list)
        try await store.saveFirewall(group: g, rules: [], blocklist: nil)
        let snapshot = try await store.loadSnapshot()
        #expect(snapshot.groups == [g] && snapshot.rules.isEmpty && snapshot.blocklists.first?.entries == list.entries)
        let archive = RulesArchive(groups: [g], rules: [])
        #expect(try RulesArchive.decode(archive.encoded()).groups.first?.subscription == nil)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        #expect(try RulesArchive.decode(encoder.encode(archive)).groups.first?.subscription == nil)
    }
}
