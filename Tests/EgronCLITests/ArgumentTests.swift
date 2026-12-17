import EgronCore
import Foundation
import Testing
@testable import EgronCLI

@Suite("Command arguments") struct ArgumentTests {
    @Test func globalJSON() throws {
        for words in [["--json", "help"], ["--help", "--json"], ["--json", "-h"], ["rules", "add", "--help", "--json"]] {
            let args = try Arguments(words)
            #expect(args.json)
            guard case .help = args.command else { Issue.record("Expected help"); return }
        }
        let args = try Arguments(["profile", "--json", "activate", "Home Office"])
        #expect(args.json)
        guard case .change(.activateProfile(let name)) = args.command else { Issue.record("Expected profile"); return }
        #expect(name == "Home Office")
    }

    @Test func explainDefaultsAndOverrides() throws {
        let base = ["explain", "--app", "com.apple.Safari"]
        guard case .explain(let host) = try Arguments(base + ["--host", "Example.COM."]).command,
              case .explain(let ip) = try Arguments(base + ["--udp", "--port", "53", "--address", "2001:db8::1",
                                                             "--incoming", "--json"]).command else {
            Issue.record("Expected probes")
            return
        }
        #expect(host.host == "example.com" && host.address == nil)
        #expect(host.port == 443 && host.transport == .tcp && host.direction == .outgoing)
        #expect(ip.host == nil && ip.address == "2001:db8::1")
        #expect(ip.port == 53 && ip.transport == .udp && ip.direction == .incoming)
    }

    @Test func addRuleHasNoProbeDefaults() throws {
        let id = UUID()
        let minimal = ["rules", "add", "ask", "--domain", "Example.org."]
        let explicit = ["rules", "add", "deny", "--address", "192.0.2.1", "--app", "/usr/bin/curl",
                        "--tcp", "--port", "80", "--incoming", "--group", id.uuidString]
        guard case .addRule(let broad) = try Arguments(minimal).command,
              case .addRule(let narrow) = try Arguments(explicit).command else {
            Issue.record("Expected new rules")
            return
        }
        #expect(broad.action == .ask && broad.server == .domain("example.org"))
        #expect(broad.app == nil && broad.port == nil && broad.transport == nil)
        #expect(broad.direction == .outgoing && broad.group == nil)
        #expect(narrow.action == .deny && narrow.server == .cidr(CIDR("192.0.2.1")!))
        #expect(narrow.app == "/usr/bin/curl" && narrow.port == 80 && narrow.transport == .tcp)
        #expect(narrow.direction == .incoming && narrow.group == id)
    }

    @Test func datesRespectUTCAndOffset() throws {
        let list = ["history", "list", "--since", "2024-02-29"]
        let export = ["history", "export", "--since", "2024-02-29T02:00:00.500+02:00", "--format", "jsonl"]
        guard case .history(let day, nil) = try Arguments(list).command,
              case .history(let instant, .jsonl) = try Arguments(export).command else {
            Issue.record("Expected history")
            return
        }
        #expect(day == Date(timeIntervalSince1970: 1_709_164_800))
        #expect(instant == day?.addingTimeInterval(0.5))
    }

    @Test(arguments: ["2023-02-29", "2024-04-31T00:00:00Z", "2024-01-01T12:00:00",
                      "2024-01-01T25:00:00Z", "2024-01-01T12:00:00Zfoo", "2024-1-1"])
    func invalidDate(_ date: String) {
        #expect(throws: (any Error).self) { try Arguments(["history", "list", "--since", date]) }
    }

    @Test(arguments: [
        "status --json --json", "status extra", "unknown", "rules remove bad", "rules import --json",
        "rules add allow", "rules add deny --host example.com --domain example.com",
        "rules add ask --address 192.0.2.1/24", "rules add unknown --host example.org",
        "rules add deny --host example.org --group bad", "profile activate", "blocklist enable bad",
        "explain --app /bin/sh --host example.com --tcp --udp", "explain --app /bin/sh --host 192.0.2.1",
        "explain --host example.org", "explain --app /bin/sh --host example.org --address 192.0.2.1",
        "explain --app /bin/sh --host example.org --port 65536", "explain --app /bin/sh --address bad",
        "explain --app /bin/sh --host example.org --incoming --incoming", "explain --app /bin/sh --domain example.org",
        "history export", "history list --format csv", "history export --format json",
        "history list --since 2024-02-29 --since 2024-03-01", "mode off"
    ])
    func invalidArguments(_ line: String) {
        #expect(throws: (any Error).self) { try Arguments(line.split(separator: " ").map(String.init)) }
    }
}
