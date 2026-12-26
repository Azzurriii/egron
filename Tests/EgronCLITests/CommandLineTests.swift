import Foundation
import Testing
import EgronCore
@testable import EgronCLI

@MainActor
@Suite("Command line") struct CommandLineTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var url: URL { folder.appendingPathComponent("egron.sqlite") }
    let app = AppIdentity(name: "=App,\"Test\"", bundleID: "org.example.egron-cli-tests", path: "/test/bin/tool",
                          signing: .developer("Test", team: "TEST"))
    let group = RuleGroup(name: "My Rules")
    let list = Blocklist(name: "Trackers", source: .imported(path: "/local"), entries: [BlocklistEntry("*.example.org")!])

    private func seed() async throws -> Rule {
        let writer = try Store(location: .file(url))
        let rule = Rule(action: .allow, condition: RuleCondition(app: .app(app.ref()), server: .host("a.example.org")), groupID: group.id)
        let session = Rule(action: .ask, condition: RuleCondition(), lifetime: .untilLogout, groupID: group.id)
        let profile = Profile(name: "Office", enabledGroupIDs: [group.id], enabledBlocklistIDs: [list.id])
        let row = Connection(app: app, endpoint: Endpoint(host: "a.example.org", ip: "192.0.2.1", port: 443, transport: .tcp),
                             bytesReceived: 31, firstSeen: Date(timeIntervalSince1970: 1_700_000_000),
                             verdict: Verdict(action: .allow, source: .rule(rule.id), reason: "Allowed"))
        try await writer.saveApps([app])
        try await writer.save(groups: [group])
        try await writer.save(rules: [rule, session])
        try await writer.save(blocklist: list)
        try await writer.save(profiles: [profile])
        try await writer.save(connections: [row])
        try await writer.setSetting(StoreKey.activeProfileID, profile.id.uuidString)
        return rule
    }

    private func object(_ output: Output, code: Int32 = 0) throws -> [String: Any] {
        #expect(output.code == code)
        return try #require(JSONSerialization.jsonObject(with: output.data) as? [String: Any])
    }

    @Test func offlineReadAndExplanationMatchProduction() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let rule = try await seed()
        let before = try Data(contentsOf: url)
        let cli = CLI(storeURL: url, canExport: { false }, appRunning: { Issue.record("Read contacted app"); return false })
        let status = try object(await cli.run(["--json", "status"]))
        #expect(status["liveFilterState"] as? String == "unknown")
        #expect(status["filterEnabled"] as? Bool == true)
        #expect(status["activeProfile"] as? String == "Office")
        #expect(status["ruleCount"] as? Int == 2 && status["blocklistCount"] as? Int == 1)

        let report = try object(await cli.run(["explain", "--host", "A.EXAMPLE.ORG", "--app", app.id, "--json"]))
        let winner = try #require(report["verdict"] as? [String: Any])
        let next = try #require(report["next"] as? [String: Any])
        let config = try await Store.readConfiguration(at: url).configuration
        let verdict = RuleEngine(config, countryOf: nil).evaluate(ConnectionRequest(app: app, host: "a.example.org", ip: nil, port: 443))
        #expect(winner["reason"] as? String == verdict.reason)
        #expect(winner["source"] as? String == "rule" && winner["id"] as? String == rule.id.uuidString)
        #expect(winner["action"] as? String == verdict.action.rawValue)
        #expect(next["source"] as? String == "blocklist" && next["entry"] as? String == "*.example.org")
        #expect((report["note"] as? String)?.contains("Session rules") == true)
        #expect(report["identitySource"] as? String == "history")
        #expect(report["liveFilterState"] as? String == "unknown")
        for noun in ["rules", "profile", "blocklist", "history"] {
            let output = await cli.run([noun, "list", "--json"])
            let items = try #require(JSONSerialization.jsonObject(with: output.data) as? [[String: Any]])
            #expect(output.code == 0 && !items.isEmpty)
            #expect(items[0]["bytesReceived"] == nil && items[0]["lifetime"] == nil)
        }
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func exportsRespectLicenseAndFormats() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let rule = try await seed()
        var cli = CLI(storeURL: url, canExport: { false })
        let history = ["history", "export", "--format"]
        for command in [["rules", "export"], history + ["csv"], history + ["jsonl"]] {
            let denial = try object(await cli.run(command + ["--json"]), code: 1)
            #expect((denial["message"] as? String)?.contains("Pro") == true)
        }
        cli.canExport = { true }
        let raw = await cli.run(["rules", "export", "--json"])
        #expect(try RulesArchive.decode(raw.data).rules.map(\.id) == [rule.id])
        let export = try object(await cli.run(history + ["csv", "--json"]))
        #expect(export["format"] as? String == "csv")
        let csv = try #require(export["data"] as? String)
        #expect(csv.contains("\"'=App,\"\"Test\"\"\""))
        #expect(csv.hasSuffix("\r\n"))
        let jsonl = try object(await cli.run(history + ["jsonl"]))
        #expect(jsonl["bytesReceived"] as? Int == 31)
        let empty = await cli.run(history + ["jsonl", "--since", "2024-01-01"])
        #expect(empty.code == 0 && empty.data.isEmpty)
    }

    @Test func exitsAndMutationsUseOnlyTheApp() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var cli = CLI(storeURL: url, appRunning: { false })
        let unknown = try object(await cli.run(["--json", "no-such-command"]), code: 2)
        #expect(unknown["code"] as? Int == 2)
        #expect(await cli.run(["status"]).code == 1)
        #expect(await cli.run(["mode", "alert"]).code == 4)
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        let rule = try await seed()
        let before = try Data(contentsOf: url)
        cli.appRunning = { true }
        var sent: [CLIChange] = []
        cli.send = { change in
            guard let data = try? JSONEncoder().encode(change), let decoded = try? JSONDecoder().decode(CLIChange.self, from: data) else {
                return CLIReply(1, "Encoding failed.")
            }
            sent.append(decoded)
            return CLIReply(3, "Authentication required.")
        }
        #expect(await cli.run(["rules", "import", folder.path]).code == 1)
        #expect(sent.isEmpty)
        let file = folder.appendingPathComponent("archive.json")
        let archive = try RulesArchive(groups: [group], rules: [rule]).encoded()
        try archive.write(to: file)
        let commands = [["mode", "silent-allow"], ["profile", "activate", "Office"],
                        ["rules", "remove", rule.id.uuidString], ["rules", "disable", rule.id.uuidString],
                        ["blocklist", "enable", list.id.uuidString], ["rules", "add", "deny", "--domain", "example.org"],
                        ["rules", "import", file.path]]
        for command in commands {
            let result = try object(await cli.run(command + ["--json"]), code: 3)
            #expect(result["code"] as? Int == 3)
        }
        try #require(sent.count == commands.count)
        guard case .addRule(let added) = sent[5], case .importRules(let imported) = sent[6] else {
            Issue.record("Unexpected changes")
            return
        }
        #expect(added.groupID == group.id && added.condition.port == .any && added.action == .deny)
        #expect(imported == archive)
        #expect(try Data(contentsOf: url) == before)
    }
}
