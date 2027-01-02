import Foundation
import Testing
@testable import EgronCore

@Suite("Formatting") struct FormattingTests {
    private let us = Locale(identifier: "en_US")

    @Test func bytes() {
        #expect(Formatting.bytes(0, locale: us) == "0 B")
        #expect(Formatting.bytes(88_000, locale: us) == "88 KB")
        #expect(Formatting.bytes(2_400_000, locale: us) == "2.4 MB")
        #expect(Formatting.bytes(46_000_000, locale: us) == "46.0 MB")
        #expect(Formatting.bytes(128_000_000, locale: us) == "128 MB")
        #expect(Formatting.bytes(1_920_000_000, locale: us) == "1.92 GB")
        #expect(Formatting.bytes(14_200_000_000, locale: us) == "14.2 GB")
        #expect(Formatting.bytes(1_310_000_000_000, locale: us) == "1.31 TB")
        #expect(Formatting.bytes(999, locale: us) == "999 B")
    }
    @Test func rates() {
        #expect(Formatting.rate(184_000, locale: us) == "184 KB/s")
        #expect(Formatting.rate(2_400_000, locale: us) == "2.4 MB/s")
        #expect(Formatting.rateParts(2_400_000, locale: us).value == "2.4" && Formatting.rateParts(2_400_000, locale: us).unit == "MB/s")
    }
    @Test func digitsFollowTheRegion() {
        let germany = Locale(identifier: "de_DE")
        #expect(Formatting.bytes(2_400_000, locale: germany) == "2,4 MB" && Formatting.count(48_112, locale: germany) == "48.112")
        #expect(Formatting.rateParts(2_400_000, locale: germany).value == "2,4")
    }
    @Test func countsAndPorts() {
        #expect(Formatting.count(1204, locale: us) == "1,204" && Formatting.count(48_112, locale: us) == "48,112" && Formatting.count(7, locale: us) == "7")
        #expect(PortServices.name(for: 443) == "https" && PortServices.display(53) == "53 (dns)" && PortServices.display(8801) == "8801")
    }
}

@Suite("Status, profiles, alerts") struct ModelTests {
    @Test func filterStatusIsHonest() {
        #expect(!FilterStatus.monitoringOnly.isFiltering && !FilterStatus.off.isFiltering && !FilterStatus.unavailable(reason: "x").isFiltering)
        #expect(!FilterStatus.unavailable(reason: "x").isLive && FilterStatus.monitoringOnly.text.contains("not filtering"))
        #expect(FilterStatus.active.isFiltering && FilterStatus.active.text == "Filter active")
        #expect(FilterStatus.unavailable(reason: "extension missing").text.contains("extension missing"))
    }

    @Test func profileSwitching() {
        let profiles = [
            Profile(name: "Home", wifiNetworks: ["Home-5G", "Home-2.4"], sortOrder: 0),
            Profile(name: "Office", wifiNetworks: ["Office-Corp"], activatesOnEthernet: true, sortOrder: 1),
            Profile(name: "Public Wi-Fi", isFallback: true, sortOrder: 2),
            Profile(name: "Manual", wifiNetworks: ["Home-5G"], autoSwitch: false, sortOrder: 3),
        ]
        func name(_ n: NetworkContext) -> String? { ProfileSwitcher.select(from: profiles, for: n)?.name }
        #expect(name(NetworkContext(ssid: "Home-5G")) == "Home")
        #expect(name(NetworkContext(ssid: "Home-2.4")) == "Home")
        #expect(name(NetworkContext(ssid: "Office-Corp")) == "Office")
        #expect(name(NetworkContext(isEthernet: true)) == "Office")
        #expect(name(NetworkContext(ssid: "Airport Free WiFi")) == "Public Wi-Fi")
        #expect(ProfileSwitcher.select(from: [], for: NetworkContext()) == nil)
    }

    @Test func alertDecisionMakesRules() throws {
        let alert = PendingAlert(app: Fx.slack, endpoint: Endpoint(host: "wss-primary.slack.com", ip: "203.0.113.24", port: 443, transport: .tcp))
        #expect(AlertDecision(action: .allow, remember: .once).makeRule(for: alert, groupID: Fx.group.id) == nil)
        let r = try #require(AlertDecision.quick(.allow).makeRule(for: alert, groupID: Fx.group.id))
        #expect(r.condition.server == .domain("slack.com") && r.condition.port == .single(443) && r.lifetime == .forever)
        let q = try #require(AlertDecision(action: .deny, serverScope: .any, portScope: .any, remember: .untilQuit).makeRule(for: alert, groupID: Fx.group.id))
        #expect(q.condition.server == .any && q.condition.port == .any && q.lifetime == .untilQuit && q.action == .deny)
        #expect(alert.dedupeKey == "com.tinyspeck.slackmacgap|wss-primary.slack.com|443|outgoing|tcp")
        #expect(Fx.engine([r], mode: .silentDeny).evaluate(alert.request).action == .allow)
    }

    @Test func rulesArchiveIsPureDataAndValidated() throws {
        let groups = [Fx.group]
        let rules = [Fx.rule(.allow, app: .app(Fx.slack.ref()), server: .domain("slack.com"), port: .single(443)),
                     Fx.rule(.deny, server: .cidr(CIDR("10.0.0.0/8")!), lifetime: .until(Fx.t0))]
        let archived = (groups: groups, rules: rules, appGroups: [AppGroup(name: "Chat", members: [Fx.slack.ref()])])
        let data = try RulesArchive(groups: archived.groups, rules: archived.rules, appGroups: archived.appGroups).encoded()
        let back = try RulesArchive.decode(data)
        #expect(back.rules.map(\.id) == archived.rules.map(\.id) && back.groups.map(\.id) == archived.groups.map(\.id))
        #expect(throws: RulesArchive.ImportError.self) { try RulesArchive.decode(Data("{\"version\": 99}".utf8)) }
        #expect(throws: RulesArchive.ImportError.self) { try RulesArchive.decode(Data("not json".utf8)) }
        var bad = archived.rules[0]; bad.condition.server = .host("exa mple.com")
        let badData = try RulesArchive(groups: archived.groups, rules: [bad]).encoded()
        #expect(throws: RulesArchive.ImportError.self) { try RulesArchive.decode(badData) }
        var orphan = archived.rules[0]; orphan.groupID = UUID()
        let orphanData = try RulesArchive(groups: archived.groups, rules: [orphan]).encoded()
        #expect(throws: RulesArchive.ImportError.self) { try RulesArchive.decode(orphanData) }
    }

    @Test func blocklistParserTreatsFilesAsData() {
        let text = """
        # comment
        ads.example.com
        *.tracker.example   # trailing comment
        0.0.0.0 hosts-style.example
        198.51.100.0/24
        $(rm -rf ~)
        two words here
        ads.example.com
        """
        let r = BlocklistParser.parse(text)
        #expect(r.entries.map(\.value) == ["ads.example.com", "*.tracker.example", "hosts-style.example", "198.51.100.0/24"])
        #expect(r.rejectedLines == 2 && r.duplicates == 1)
    }
}

@Suite("Rule analysis") struct AnalyzerTests {
    @Test func indexedRedundancyAgreesWithExhaustiveCoverage() throws {
        let servers: [ServerMatcher] = [
            .any, .appleDomains, .domain("Apple.COM."), .host("api.apple.com"),
            .domain("chat.example"), .domain("cdn.chat.example"), .host("CDN.chat.example."),
            .host("notchat.example"), .host(String(repeating: "a", count: 254) + ".chat.example"),
            .cidr(try #require(CIDR("192.0.2.0/24"))), .cidr(try #require(CIDR("192.0.2.4")))
        ]
        for server in servers {
            var rules = [Fx.rule(.deny, server: server)]
            for target in servers {
                rules.append(Fx.rule(.deny, app: .app(Fx.slack.ref()), server: target))
                rules.append(Fx.rule(.allow, server: target, enabled: false))
                rules.append(Fx.rule(.allow, server: target, lifetime: .until(Fx.t0)))
            }
            rules[3].isPriority = true
            rules[4].exceptionForBlocklistID = UUID()
            let active = rules.filter { $0.isEnabled && !$0.lifetime.isExpired(at: Fx.t0) }
            let expected = rules.filter { r in
                r.isEnabled && r.exceptionForBlocklistID == nil &&
                    active.contains { $0.id != r.id && RuleAnalyzer.covers($0, r) }
            }
            #expect(RuleAnalyzer.redundantRuleIDs(in: rules, now: Fx.t0) == Set(expected.map(\.id)))
        }
    }

    @Test func aBroaderRuleThatEndsSoonerIsNotAReplacement() {
        let slack = AppMatcher.app(Fx.slack.ref()), hour = Fx.t0.addingTimeInterval(3600)
        func redundant(_ broad: RuleLifetime, _ narrow: RuleLifetime) -> Bool {
            let kept = Fx.rule(.deny, app: slack, server: .host("ads.example.com"), lifetime: narrow)
            return !RuleAnalyzer.redundantRuleIDs(in: [Fx.rule(.deny, app: slack, lifetime: broad), kept], now: Fx.t0).isEmpty
        }
        for lifetime in [RuleLifetime.until(hour), .untilQuit, .untilLogout, .untilRestart] {
            #expect(!redundant(lifetime, .forever))
            #expect(redundant(.forever, lifetime) && redundant(lifetime, lifetime))
        }
        #expect(redundant(.until(hour), .until(hour.addingTimeInterval(-60))) && !redundant(.until(hour), .until(hour.addingTimeInterval(60))))
    }

    /// Deleting a rule listed as redundant changes no verdict, for every combination of three rules from this pool.
    @Test func deletingARedundantRuleChangesNoVerdict() {
        let extra = RuleGroup(name: "Extra"), off = RuleGroup(name: "Off", isEnabled: false), groups = [Fx.group, extra, off]
        let profiles = [Profile(name: "All", enabledGroupIDs: Set(groups.map(\.id))), Profile(name: "Home", enabledGroupIDs: [Fx.group.id])]
        let servers: [ServerMatcher] = [.any, .domain("example.com"), .domain("cdn.example.com"), .host("ads.cdn.example.com")]
        var pool: [Rule] = []
        for server in servers {
            for action in [RuleAction.allow, .deny] {
                pool.append(Fx.rule(action, server: server))
                pool.append(Fx.rule(action, server: server, port: .single(443), group: extra))
            }
            pool.append(Fx.rule(.deny, server: server, transport: .tcp, group: off))
            pool.append(Fx.rule(.deny, server: server, transport: .tcp, lifetime: .until(Fx.t0.addingTimeInterval(60))))
        }
        let requests = ["example.com", "cdn.example.com", "ads.cdn.example.com", "other.example"].map { Fx.req(host: $0) }
        func verdicts(_ rules: [Rule], _ profile: Profile) -> [RuleAction] {
            let engine = Fx.engine(rules, groups: groups, profile: profile, mode: .alert)
            return [Fx.t0, Fx.t0.addingTimeInterval(120)].flatMap { now in requests.map { engine.evaluate($0, now: now).action } }
        }
        var listed = 0, changed = 0
        for a in pool.indices {
            for b in pool.indices.dropFirst(a + 1) {
                for c in pool.indices.dropFirst(b + 1) {
                    let rules = [pool[a], pool[b], pool[c]]
                    let redundant = RuleAnalyzer.redundantRuleIDs(in: rules, groups: groups, profiles: profiles, now: Fx.t0)
                    guard !redundant.isEmpty else { continue }
                    listed += 1
                    let kept = rules.filter { !redundant.contains($0.id) }
                    if profiles.contains(where: { verdicts(rules, $0) != verdicts(kept, $0) }) { changed += 1 }
                }
            }
        }
        #expect(listed > 0 && changed == 0, "\(changed) of \(listed)")
    }

    @Test func parentAndHelperOrInterfaceNameAndKindCanBothMatch() {
        var app = Fx.slack
        app.helperBundleID = "com.example.helper"
        var helper = app.ref()
        helper.bundleID = app.helperBundleID
        let broad = Fx.rule(.deny, server: .domain("example.com"))
        var middle = Fx.rule(.allow, app: .app(helper), server: .domain("cdn.example.com"))
        var narrow = Fx.rule(.deny, app: .app(app.ref()), server: .host("ads.cdn.example.com"))
        let request = Fx.req(app, host: "ads.cdn.example.com")
        func check(_ middle: Rule, _ narrow: Rule) {
            let rules = [broad, middle, narrow]
            #expect(Fx.engine(rules).evaluate(request, now: Fx.t0).action == .deny)
            #expect(Fx.engine([broad, middle]).evaluate(request, now: Fx.t0).action == .allow)
            #expect(!RuleAnalyzer.redundantRuleIDs(in: rules, now: Fx.t0).contains(narrow.id))
        }
        check(middle, narrow)
        middle.condition.app = .any
        middle.condition.interface = .named("en0")
        narrow.condition.interface = .kind(.wifi)
        check(middle, narrow)
    }

    @Test func anAddressAndANameCanMatchTheSameRequest() throws {
        let broad = Fx.rule(.deny)
        let middle = Fx.rule(.allow, server: .domain("example.com"))
        let narrow = Fx.rule(.deny, server: .cidr(try #require(CIDR("203.0.113.24"))))
        let request = Fx.req(host: "ads.example.com")
        #expect(Fx.engine([broad, middle, narrow]).evaluate(request, now: Fx.t0).action == .deny)
        #expect(Fx.engine([broad, middle]).evaluate(request, now: Fx.t0).action == .allow)
        #expect(RuleAnalyzer.redundantRuleIDs(in: [broad, middle, narrow], now: Fx.t0).isEmpty)
    }

    @Test func differentTeamsAndPathsCannotCoverEachOther() {
        for by in [IdentifyBy.signature, .path] {
            var other = Fx.slack.ref(by: by)
            other.teamID = "OTHER"
            other.path = "/another/path"
            let broad = Fx.rule(.deny, app: .app(other))
            let narrow = Fx.rule(.deny, app: .app(Fx.slack.ref(by: by)), server: .host("ads.example"))
            #expect(!RuleAnalyzer.covers(broad, narrow))
        }
    }

    @Test func blocklistCanWinAfterDeletingAnOrdinaryAllow() {
        let lists = [Fx.blocklist(["ads.example.com"])]
        let broad = Fx.rule(.allow)
        let narrow = Fx.rule(.allow, server: .host("ads.example.com"))
        let request = Fx.req(host: "ads.example.com")
        #expect(Fx.engine([broad, narrow], blocklists: lists).evaluate(request, now: Fx.t0).action == .allow)
        #expect(Fx.engine([broad], blocklists: lists).evaluate(request, now: Fx.t0).action == .deny)
        #expect(RuleAnalyzer.redundantRuleIDs(in: [broad, narrow], hasBlocklists: true, now: Fx.t0).isEmpty)
        let port = Fx.rule(.allow, server: narrow.condition.server, port: .single(443))
        #expect(RuleAnalyzer.redundantRuleIDs(in: [narrow, port], hasBlocklists: true, now: Fx.t0) == [port.id])
    }

    @Test func equivalentDomainsKeepOneRule() {
        let rules = [Fx.rule(.deny, server: .domain("Example.COM.")), Fx.rule(.deny, server: .domain("example.com"))]
        #expect(RuleAnalyzer.redundantRuleIDs(in: rules, now: Fx.t0).count == 1)
    }

    @Test func suggestionsFlagRedundantMissingAndUnused() {
        let now = Fx.t0
        let broad = Fx.rule(.allow, app: .app(Fx.slack.ref()))
        let narrow = Fx.rule(.allow, app: .app(Fx.slack.ref()), server: .domain("slack-edge.com"))
        var missing = Fx.rule(.allow, app: .app(AppRef(name: "Figma", bundleID: "com.figma.Desktop", path: "/Applications/Figma.app/Contents/MacOS/Figma")))
        missing.lastMatchedAt = now
        var unused = Fx.rule(.deny, app: .app(Fx.safari.ref()), server: .domain("old.example"))
        unused.lastMatchedAt = now.addingTimeInterval(-94 * 86_400)
        var exception = Fx.rule(.allow, app: .app(Fx.slack.ref()), server: .host("cdn.adserver.example"))
        exception.exceptionForBlocklistID = UUID()
        let s = RuleAnalyzer.suggestions(rules: [broad, narrow, missing, unused, exception], groups: [Fx.group], now: now) { $0.name != "Figma" }
        let byRule = Dictionary(uniqueKeysWithValues: s.map { ($0.ruleID, $0.kind) })
        #expect(byRule[narrow.id] == .redundant && byRule[missing.id] == .appMissing && byRule[unused.id] == .unused)
        #expect(byRule[broad.id] == nil && byRule[exception.id] == nil)
    }

    @Test func factsNameConflictsAndState() {
        let allow = Fx.rule(.allow, server: .domain("slack.com"))
        let deny = Fx.rule(.deny, server: .domain("slack.com"))
        #expect(RuleAnalyzer.facts(about: deny, in: [allow, deny], groups: [Fx.group]).contains(.winsTie(with: allow)))
        var off = allow; off.isEnabled = false
        #expect(RuleAnalyzer.facts(about: off, in: [off], groups: [Fx.group]).first == .ruleOff)
    }

    @Test func evaluatorAdapterMatchesEngine() {
        let rule = Fx.rule(.deny, server: .domain("slack.com"))
        let cfg = FilterConfiguration(rules: [rule], groups: [Fx.group], mode: .silentAllow)
        let v = RuleEngineEvaluator().evaluate(Fx.req(), configuration: cfg, now: Fx.t0)
        #expect(v.action == .deny && v.matchedRuleID == rule.id)
    }
}

@Suite("Filter IPC") struct FilterIPCTests {
    @Test func machServiceNameComesFromTheExtensionInfoPlist() {
        let info: [String: Any] = ["NetworkExtension": ["NEMachServiceName": "TEAM.io.egron.app.filter.v6"]]
        #expect(FilterIPC.machServiceName(extensionInfo: info) == "TEAM.io.egron.app.filter.v6")
    }

    @Test func missingOrEmptyMachServiceNameIsNil() {
        #expect(FilterIPC.machServiceName(extensionInfo: nil) == nil)
        #expect(FilterIPC.machServiceName(extensionInfo: ["NetworkExtension": [String: Any]()]) == nil)
        #expect(FilterIPC.machServiceName(extensionInfo: ["NetworkExtension": ["NEMachServiceName": ""]]) == nil)
    }
}
