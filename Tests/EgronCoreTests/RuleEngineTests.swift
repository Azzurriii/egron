import Foundation
import Testing
@testable import EgronCore

@Suite("RuleEngine precedence") struct RuleEnginePrecedenceTests {
    typealias F = Fx

    @Test func indexedVerdictsAgreeWithScanningEveryTrackerRule() {
        let domains = TrackerListTests.catalog.trackers.filter { !$0.isNeeded }.flatMap(\.domains)
        let rules = domains.map { F.rule(.deny, app: .app(F.safari.ref()), server: .domain($0)) }
        let engine = F.engine(rules)
        let hosts = TrackerListTests.catalog.trackers.flatMap { $0.domains + $0.offListDomains }
        #expect(!rules.isEmpty)
        for host in hosts {
            let request = F.req(F.safari, host: host)
            let matches = engine.applicableRules(for: request, now: F.t0)
            // In this corpus only the domain varies. Unrelated rules must never reach the matcher.
            var visited: [UUID] = []
            engine.forEachCandidate(for: request, country: nil) { visited.append($0.id) }
            #expect(visited.count == matches.count && Set(visited) == Set(matches.map(\.id)))
            let winner = matches.max { $0.condition.specificity < $1.condition.specificity }
            let expected = winner.map { Verdict(action: $0.action, source: .rule($0.id), reason: $0.title()) }
                ?? F.engine([]).evaluate(request, now: F.t0)
            #expect(engine.evaluate(request, now: F.t0) == expected)
        }
    }

    @Test func indexedCandidatesIncludeAllSuffixesAndRetainPinChecks() {
        var app = F.node
        app.signing.cdhash = "original"
        var priority = F.rule(.deny, app: .app(app.ref()), server: .domain(" SLACK.COM. "))
        priority.isPriority = true
        let exact = F.rule(.allow, server: .host("WSS-PRIMARY.SLACK.COM."))
        let engine = F.engine([exact, priority])
        #expect(engine.evaluate(F.req(app)).matchedRuleID == priority.id)
        #expect(engine.evaluate(F.req(app, host: "notslack.com")).matchedRuleID == nil)
        #expect(engine.evaluate(F.req(app, host: String(repeating: "a.", count: 130) + "slack.com")).matchedRuleID == priority.id)
        app.signing.cdhash = "replacement"
        #expect(engine.evaluate(F.req(app)).matchedRuleID == exact.id)
        #expect(engine.evaluate(F.req(app, host: "slack.com")).reason.contains("program changed"))
        #expect(!engine.evaluate(F.req(app, host: nil)).reason.contains("program changed"))
    }

    @Test func specificServerBeatsBroader() {
        let any = F.rule(.deny)
        let cidr = F.rule(.allow, server: .cidr(CIDR("203.0.113.0/24")!))
        let domain = F.rule(.deny, server: .domain("slack.com"))
        let host = F.rule(.allow, server: .host("wss-primary.slack.com"))
        #expect(F.engine([any, cidr]).evaluate(F.req()).action == .allow)
        #expect(F.engine([any, cidr, domain]).evaluate(F.req()).action == .deny)
        let v = F.engine([any, cidr, domain, host]).evaluate(F.req())
        #expect(v.action == .allow)
        #expect(v.matchedRuleID == host.id)
    }

    @Test func deeperDomainBeatsShallower() {
        let shallow = F.rule(.deny, server: .domain("slack.com"))
        let deep = F.rule(.allow, server: .domain("wss-primary.slack.com"))
        #expect(F.engine([shallow, deep]).evaluate(F.req()).action == .allow)
    }

    @Test func longerPrefixBeatsShorter() {
        let wide = F.rule(.deny, server: .cidr(CIDR("203.0.0.0/8")!))
        let narrow = F.rule(.allow, server: .cidr(CIDR("203.0.113.0/24")!))
        #expect(F.engine([wide, narrow]).evaluate(F.req()).action == .allow)
    }

    @Test func specificPortBeatsAnyPort() {
        let any = F.rule(.deny, server: .domain("slack.com"))
        let port = F.rule(.allow, server: .domain("slack.com"), port: .single(443))
        #expect(F.engine([any, port]).evaluate(F.req()).action == .allow)
        #expect(F.engine([any, port]).evaluate(F.req(port: 80)).action == .deny)
    }

    @Test func appSpecificBeatsGroupBeatsAnyApp() {
        let appGroup = AppGroup(name: "Chat", members: [F.slack.ref()])
        let anyApp = F.rule(.deny, server: .domain("slack.com"))
        let grp = F.rule(.allow, app: .group(appGroup.id), server: .domain("slack.com"))
        let app = F.rule(.deny, app: .app(F.slack.ref()), server: .domain("slack.com"))
        #expect(F.engine([anyApp, grp], appGroups: [appGroup]).evaluate(F.req()).action == .allow)
        #expect(F.engine([anyApp, grp, app], appGroups: [appGroup]).evaluate(F.req()).action == .deny)
    }

    @Test func crossDimensionOrderIsServerThenPortThenApp() {
        // Server is compared first: a domain rule for any app beats an app rule for any server.
        let allowSlackAnywhere = F.rule(.allow, app: .app(F.slack.ref()))
        let denyDomainForAll = F.rule(.deny, server: .domain("slack.com"))
        #expect(F.engine([allowSlackAnywhere, denyDomainForAll]).evaluate(F.req()).action == .deny)
        // Port is compared before app.
        let appOnly = F.rule(.allow, app: .app(F.slack.ref()), server: .domain("slack.com"))
        let portOnly = F.rule(.deny, server: .domain("slack.com"), port: .single(443))
        #expect(F.engine([appOnly, portOnly]).evaluate(F.req()).action == .deny)
    }

    @Test func denyBeatsAllowAtEqualSpecificity() {
        let allow = F.rule(.allow, server: .domain("slack.com"), created: F.t0.addingTimeInterval(100))
        let deny = F.rule(.deny, server: .domain("slack.com"))
        #expect(F.engine([allow, deny]).evaluate(F.req()).action == .deny)
        #expect(F.engine([deny, allow]).evaluate(F.req()).action == .deny)
    }

    @Test func newestBreaksRemainingTies() {
        let older = F.rule(.allow, server: .domain("slack.com"), created: F.t0)
        let newer = F.rule(.allow, server: .domain("slack.com"), created: F.t0.addingTimeInterval(60))
        #expect(F.engine([older, newer]).evaluate(F.req()).matchedRuleID == newer.id)
        #expect(F.engine([newer, older]).evaluate(F.req()).matchedRuleID == newer.id)
    }

    @Test func askRuleSitsBetweenDenyAndAllow() {
        let allow = F.rule(.allow, server: .domain("slack.com"))
        let ask = F.rule(.ask, server: .domain("slack.com"))
        let deny = F.rule(.deny, server: .domain("slack.com"))
        #expect(F.engine([allow, ask]).evaluate(F.req()).action == .ask)
        #expect(F.engine([allow, ask, deny]).evaluate(F.req()).action == .deny)
    }

    @Test func disabledRulesAndGroupsAreSkipped() {
        let off = F.rule(.deny, enabled: false)
        #expect(F.engine([off], mode: .silentAllow).evaluate(F.req()).action == .allow)
        var disabledGroup = F.group; disabledGroup.isEnabled = false
        let r = F.rule(.deny, group: disabledGroup)
        #expect(F.engine([r], groups: [disabledGroup], mode: .silentAllow).evaluate(F.req()).action == .allow)
    }

    @Test func groupsOutsideTheActiveProfileAreSkipped() {
        let privacy = RuleGroup(name: "Strict Privacy")
        let denyAll = F.rule(.deny, group: privacy)
        let homeProfile = Profile(name: "Home", enabledGroupIDs: [F.group.id])
        let strictProfile = Profile(name: "Strict", enabledGroupIDs: [F.group.id, privacy.id])
        let groups = [F.group, privacy]
        #expect(F.engine([denyAll], groups: groups, profile: homeProfile, mode: .silentAllow).evaluate(F.req()).action == .allow)
        #expect(F.engine([denyAll], groups: groups, profile: strictProfile, mode: .silentAllow).evaluate(F.req()).action == .deny)
        #expect(F.engine([denyAll], groups: groups, profile: nil, mode: .silentAllow).evaluate(F.req()).action == .deny)
    }

    @Test func expiredTemporaryRulesAreSkipped() {
        let past = F.rule(.deny, lifetime: .until(F.t0.addingTimeInterval(-1)))
        let future = F.rule(.deny, lifetime: .until(F.t0.addingTimeInterval(60)))
        let e1 = F.engine([past], mode: .silentAllow)
        #expect(e1.evaluate(F.req(), now: F.t0).action == .allow)
        let e2 = F.engine([future], mode: .silentAllow)
        #expect(e2.evaluate(F.req(), now: F.t0).action == .deny)
        #expect(e2.evaluate(F.req(), now: F.t0.addingTimeInterval(61)).action == .allow)   // expires while running
    }

    @Test func modeDefaultsApplyWhenNothingMatches() {
        let r = F.req()
        #expect(F.engine([], mode: .alert).evaluate(r).action == .ask)
        #expect(F.engine([], mode: .silentAllow).evaluate(r).action == .allow)
        #expect(F.engine([], mode: .silentDeny).evaluate(r).action == .deny)
        if case .modeDefault(let m) = F.engine([], mode: .silentDeny).evaluate(r).source { #expect(m == .silentDeny) } else { Issue.record("expected mode default") }
    }

    @Test func incomingDefaultComesFromTheProfile() {
        let incoming = F.req(direction: .incoming)
        var p = Profile(name: "Home", incomingDefault: .deny, enabledGroupIDs: [F.group.id])
        #expect(F.engine([], profile: p, mode: .silentAllow).evaluate(incoming).action == .deny)
        p.incomingDefault = .allow
        #expect(F.engine([], profile: p, mode: .silentDeny).evaluate(incoming).action == .allow)
    }

    @Test func aCountryRanksBetweenAddressRangesAndAnyServer() {
        func action(_ rules: [Rule], blocklists: [Blocklist] = []) -> RuleAction {
            RuleEngine(rules: rules, groups: [F.group], blocklists: blocklists, countryOf: { _ in "DE" }).evaluate(F.req()).action
        }
        let country = F.rule(.deny, server: .country(["DE"]))
        #expect(action([F.rule(.allow, app: .app(F.slack.ref()), port: .single(443)), country]) == .deny)
        #expect(action([F.rule(.allow, server: .cidr(CIDR("203.0.0.0/8")!)), country]) == .allow)
        #expect(action([F.rule(.allow, server: .domain("slack.com")), country]) == .allow)
        #expect(action([F.rule(.allow, server: .host("wss-primary.slack.com")), country]) == .allow)
        // Fewer countries are narrower; with as many, deny wins.
        #expect(action([F.rule(.allow, server: .country(["DE"])), F.rule(.deny, server: .country(["DE", "FR"]))]) == .allow)
        #expect(action([F.rule(.allow, server: .country(["DE"])), country]) == .deny)
        // "Only servers in my country", which a blocklist still beats.
        let mine = [F.rule(.allow, server: .country(["DE"])), F.rule(.deny)]
        #expect(action(mine) == .allow)
        #expect(action(mine, blocklists: [F.blocklist(["203.0.113.0/24"])]) == .deny)
    }

    @Test func lockdownOverridesPriorityPauseAndModeAcrossFilterRestart() throws {
        var allow = F.rule(.allow, direction: .both)
        allow.isPriority = true
        var config = F.engine([allow], blocklists: [F.blocklist(["slack.com"])], mode: .silentAllow).configuration
        let cache = CachedRuleEvaluator()
        #expect(cache.engine(for: config).evaluate(F.req()).matchedRuleID == allow.id)
        config.lockdown = true
        #expect(cache.engine(for: config).evaluate(F.req()).source == .lockdown)
        config.pause = FilterPause(until: nil)
        config.filterEnabled = false
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var shipping = BlocklistShipping()
        let update = shipping.update(for: config)
        let store = BlocklistContentStore(directory: dir)
        #expect(store.merge(update)?.lockdown == true)
        let file = dir.appendingPathComponent("configuration.json")
        try #require(FilterIPC.encode(update.configuration)).write(to: file, options: .atomic)
        let data = try Data(contentsOf: file)
        let saved = try #require(FilterIPC.decode(FilterConfiguration.self, from: data))
        var restored = BlocklistContentStore(directory: dir).fill(saved)
        #expect(restored.blocklists.first?.entries == config.blocklists.first?.entries)
        let engine = RuleEngine(restored, countryOf: nil)
        for request in [F.req(), F.req(host: "localhost", ip: nil), F.req(host: "localhost", ip: "10.0.0.1"),
                        F.req(ip: "192.168.1.2", direction: .incoming), F.req(port: 53, transport: .udp)] {
            let verdict = engine.evaluate(request)
            #expect(verdict.action == .deny && verdict.source == .lockdown)
        }
        restored.lockdown = false
        restored.filterEnabled = true
        restored.pause = nil
        #expect(RuleEngine(restored, countryOf: nil).evaluate(F.req()).matchedRuleID == allow.id)
    }

    @Test func lockdownAllowsOnlyLoopbackAndSystemDHCP() {
        let engine = RuleEngine(rules: [F.rule(.deny, direction: .both)], groups: [F.group], lockdown: true)
        for ip in ["127.0.0.1", "127.9.8.7", "::1", "::ffff:127.0.0.1"] {
            #expect(engine.evaluate(F.req(ip: ip)).action == .allow)
            #expect(engine.evaluate(F.req(ip: ip, direction: .incoming)).action == .allow)
        }
        var daemon = AppIdentity(name: "configd", path: "/usr/libexec/configd", signing: .apple)
        #expect(engine.evaluate(F.req(daemon, port: 67, transport: .udp, direction: .incoming)).action == .allow)
        #expect(engine.evaluate(F.req(daemon, port: 547, transport: .udp)).action == .allow)
        #expect(engine.evaluate(F.req(daemon, port: 53, transport: .udp)).action == .deny)
        daemon.signing = .adHoc
        #expect(engine.evaluate(F.req(daemon, port: 67, transport: .udp)).action == .deny)
    }

    @Test func legacyConfigurationsStartUnlocked() throws {
        let data = try JSONEncoder().encode(FilterConfiguration())
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "lockdown")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        #expect(FilterIPC.decode(FilterConfiguration.self, from: legacy)?.lockdown == false)
    }

    @Test func systemDHCPRepliesAreAllowedOverIncomingDenyAndRules() {
        let configd = AppIdentity(name: "configd", path: "/usr/libexec/configd", signing: .apple)
        let p = Profile(name: "Home", incomingDefault: .deny, enabledGroupIDs: [F.group.id])
        let denyAll = F.rule(.deny, direction: .both)
        let e = F.engine([denyAll], profile: p, mode: .silentDeny)
        let offer = F.req(configd, host: nil, ip: "172.20.10.1", port: 67, transport: .udp, direction: .incoming)
        #expect(e.evaluate(offer).action == .allow)
        #expect(e.evaluate(offer).source == .systemEssential)
        #expect(e.evaluate(F.req(configd, host: nil, ip: "ff02::1:2", port: 547, transport: .udp)).action == .allow)
    }

    @Test func dhcpExemptionNeedsTheSignedSystemDaemon() {
        let p = Profile(name: "Home", incomingDefault: .deny, enabledGroupIDs: [F.group.id])
        let e = RuleEngine(groups: [F.group], profile: p, mode: .silentDeny, allowIncomingFromLocalNetwork: false)
        let impostor = AppIdentity(name: "configd", path: "/usr/libexec/configd", signing: .adHoc)
        #expect(e.evaluate(F.req(impostor, host: nil, ip: "172.20.10.1", port: 67, transport: .udp, direction: .incoming)).action == .deny)
        #expect(e.evaluate(F.req(F.node, host: nil, ip: "172.20.10.1", port: 67, transport: .udp, direction: .incoming)).action == .deny)
        let configd = AppIdentity(name: "configd", path: "/usr/libexec/configd", signing: .apple)
        #expect(e.evaluate(F.req(configd, host: nil, ip: "172.20.10.1", port: 53, transport: .udp)).action == .deny)
        #expect(e.evaluate(F.req(configd, host: nil, ip: "172.20.10.1", port: 67, transport: .tcp)).action == .deny)
    }

    @Test func directionConditionIsRespected() {
        let denyIncoming = Profile(name: "Home", incomingDefault: .deny, enabledGroupIDs: [F.group.id])
        let outOnly = F.rule(.allow, direction: .outgoing)
        #expect(F.engine([outOnly], profile: denyIncoming, mode: .silentDeny).evaluate(F.req(direction: .incoming)).action == .deny)
        let both = F.rule(.allow, direction: .both)
        #expect(F.engine([both], profile: denyIncoming, mode: .silentDeny).evaluate(F.req(direction: .incoming)).action == .allow)
    }

    @Test func incomingIsAllowedUnlessTheUserChoosesDeny() {
        let incoming = F.req(direction: .incoming)
        #expect(F.engine([], mode: .silentDeny).evaluate(incoming).action == .allow)
        #expect(Profile(name: "New").incomingDefault == .allow)
        #expect(F.engine([], profile: Profile(name: "New", enabledGroupIDs: [F.group.id]), mode: .silentDeny).evaluate(incoming).action == .allow)
    }

    @Test func quicMatchesUDPRules() {
        let udp = F.rule(.allow, transport: .udp)
        #expect(F.engine([udp], mode: .silentDeny).evaluate(F.req(transport: .quic)).action == .allow)
        #expect(F.engine([udp], mode: .silentDeny).evaluate(F.req(transport: .tcp)).action == .deny)
    }

    @Test func reasonStringNamesTheRule() {
        let r = F.rule(.allow, app: .app(F.slack.ref()), server: .domain("slack.com"))
        #expect(F.engine([r]).evaluate(F.req()).reason == "Allow Slack → any server in slack.com")
        let d = F.rule(.deny, server: .domain("tracker-network.example"))
        #expect(F.engine([d]).evaluate(F.req(host: "ads.tracker-network.example")).reason == "Deny all → any server in tracker-network.example")
    }

    @Test func filterOffAllowsEverything() {
        let e = RuleEngine(rules: [F.rule(.deny)], groups: [F.group], mode: .silentDeny, filterEnabled: false)
        let v = e.evaluate(F.req())
        #expect(v.action == .allow)
        #expect(v.source == .filterDisabled)
    }

    @Test func appIdentificationBySignatureAndPath() {
        let bySig = F.rule(.allow, app: .app(F.slack.ref(by: .signature)))
        #expect(F.engine([bySig], mode: .silentDeny).evaluate(F.req()).action == .allow)
        #expect(F.engine([bySig], mode: .silentDeny).evaluate(F.req(F.safari)).action == .deny)
        let nodeRule = F.rule(.allow, app: .app(F.node.ref()))
        #expect(F.engine([nodeRule], mode: .silentDeny).evaluate(F.req(F.node)).action == .allow)
        var moved = F.node; moved.path = "/usr/local/bin/node"; moved.id = moved.path
        #expect(F.engine([nodeRule], mode: .silentDeny).evaluate(F.req(moved)).action == .deny)
    }
}

@Suite("Blocklists in the engine") struct BlocklistEngineTests {
    typealias F = Fx

    @Test func blocklistDeniesAndNamesTheEntry() {
        let bl = F.blocklist(["*.tracker-network.example"], name: "Trackers & ads")
        let e = F.engine([], blocklists: [bl], mode: .silentAllow)
        let v = e.evaluate(F.req(F.safari, host: "ads.tracker-network.example", ip: "198.51.100.201"))
        #expect(v.action == .deny)
        #expect(v.matchedBlocklistID == bl.id)
        #expect(v.reason.contains("Trackers & ads") && v.reason.contains("*.tracker-network.example"))
        #expect(e.evaluate(F.req(F.safari, host: "www.apple.com", ip: "192.0.2.80")).action == .allow)
    }

    @Test func wildcardCoversBareDomainButNotLookalikes() {
        let e = F.engine([], blocklists: [F.blocklist(["*.tracker.example"])], mode: .silentAllow)
        #expect(e.evaluate(F.req(host: "tracker.example")).action == .deny)
        #expect(e.evaluate(F.req(host: "a.b.tracker.example")).action == .deny)
        #expect(e.evaluate(F.req(host: "nottracker.example")).action == .allow)
    }

    @Test func userAllowOfEqualSpecificityBeatsBlocklist() {
        let bl = F.blocklist(["*.adserver.example"])
        let exception = F.rule(.allow, server: .domain("adserver.example"))
        let e = F.engine([exception], blocklists: [bl], mode: .silentAllow)
        let v = e.evaluate(F.req(host: "cdn.adserver.example"))
        #expect(v.action == .allow)
        #expect(v.matchedRuleID == exception.id)
    }

    @Test func narrowerUserAllowBeatsBlocklist() {
        let bl = F.blocklist(["*.adserver.example"])
        let exception = F.rule(.allow, server: .host("cdn.adserver.example"))
        let e = F.engine([exception], blocklists: [bl], mode: .silentAllow)
        #expect(e.evaluate(F.req(host: "cdn.adserver.example")).action == .allow)
        #expect(e.evaluate(F.req(host: "x.adserver.example")).action == .deny)
    }

    @Test func broaderUserAllowLosesToBlocklist() {
        let bl = F.blocklist(["*.tracker.example"])
        let broad = F.rule(.allow, app: .app(F.safari.ref()))
        let e = F.engine([broad], blocklists: [bl], mode: .silentAllow)
        let v = e.evaluate(F.req(F.safari, host: "ads.tracker.example"))
        #expect(v.action == .deny)
        #expect(v.matchedBlocklistID == bl.id)
    }

    @Test func blocklistIPAndCIDREntries() {
        let bl = F.blocklist(["198.51.100.0/24", "203.0.113.66"])
        let e = F.engine([], blocklists: [bl], mode: .silentAllow)
        #expect(e.evaluate(F.req(host: nil, ip: "198.51.100.7")).action == .deny)
        #expect(e.evaluate(F.req(host: nil, ip: "203.0.113.66")).action == .deny)
        #expect(e.evaluate(F.req(host: nil, ip: "203.0.113.67")).action == .allow)
    }

    @Test func disabledBlocklistAndProfileScopingAreHonoured() {
        let off = F.blocklist(["*.x.example"], enabled: false)
        #expect(F.engine([], blocklists: [off], mode: .silentAllow).evaluate(F.req(host: "a.x.example")).action == .allow)
        let on = F.blocklist(["*.x.example"])
        let withList = Profile(name: "Office", enabledGroupIDs: [F.group.id], enabledBlocklistIDs: [on.id])
        let without = Profile(name: "Home", enabledGroupIDs: [F.group.id], enabledBlocklistIDs: [])
        #expect(F.engine([], blocklists: [on], profile: withList, mode: .silentAllow).evaluate(F.req(host: "a.x.example")).action == .deny)
        #expect(F.engine([], blocklists: [on], profile: without, mode: .silentAllow).evaluate(F.req(host: "a.x.example")).action == .allow)
    }

    @Test func blocklistsOnlyApplyToOutgoing() {
        let e = F.engine([], blocklists: [F.blocklist(["*.x.example"])], mode: .silentAllow)
        #expect(e.evaluate(F.req(host: "a.x.example", direction: .incoming)).source == .incomingDefault)
    }
}

@Suite("RuleEngine schedules") struct RuleEngineScheduleTests {
    typealias F = Fx
    static let workHours = RuleSchedule(weekdays: RuleSchedule.workdays, start: 9 * 60, end: 17 * 60)

    static func engine(_ rules: [Rule], mode: OperatingMode = .alert) -> RuleEngine {
        var e = F.engine(rules, mode: mode)
        e.timeZone = RuleScheduleTests.berlin
        return e
    }

    @Test func ruleOutsideItsWindowFallsThroughToTheNextRule() {
        var deny = F.rule(.deny, server: .domain("slack.com"))
        deny.schedule = Self.workHours
        let allow = F.rule(.allow)
        let e = Self.engine([deny, allow])
        let monday10 = RuleScheduleTests.at(23, 10), monday20 = RuleScheduleTests.at(23, 20)
        #expect(e.evaluate(F.req(), now: monday10).matchedRuleID == deny.id)
        #expect(e.evaluate(F.req(), now: monday20).matchedRuleID == allow.id)
        // With nothing else, the mode decides outside the window.
        #expect(Self.engine([deny]).evaluate(F.req(), now: monday20).source == .modeDefault(.alert))
    }

    @Test func scheduleDoesNotChangePrecedence() {
        // Inside its window a scheduled broad rule still loses to a more specific one.
        var broad = F.rule(.deny)
        broad.schedule = Self.workHours
        let specific = F.rule(.allow, server: .domain("slack.com"))
        #expect(Self.engine([broad, specific]).evaluate(F.req(), now: RuleScheduleTests.at(23, 10)).matchedRuleID == specific.id)
    }

    @Test func timeZoneChangeAppliesToTheEngine() {
        var deny = F.rule(.deny)
        deny.schedule = Self.workHours
        var e = Self.engine([deny])
        let instant = RuleScheduleTests.at(23, 10)
        #expect(e.evaluate(F.req(), now: instant).action == .deny)
        e.timeZone = RuleScheduleTests.tokyo
        #expect(e.evaluate(F.req(), now: instant).action == .ask)
    }
}

struct ReportOnlyTests {
    @Test func reportNeverDeniesAndShowsOutgoingMatchesInOrder() async throws {
        var list = Fx.blocklist(["*.example.com", "203.0.113.0/24"])
        list.status = .reportOnly
        let decoded = try JSONDecoder().decode(Blocklist.self, from: JSONEncoder().encode(list))
        #expect(!decoded.isEnabled && decoded.status == .reportOnly)
        let engine = Fx.engine([], blocklists: [decoded])
        #expect(engine.evaluate(Fx.req()).action == .ask)
        func flow(_ host: String, direction: TrafficDirection = .outgoing) -> Connection {
            Connection(app: Fx.slack, endpoint: Endpoint(host: host, ip: "203.0.113.24", port: 443, transport: .tcp),
                       direction: direction, verdict: Verdict(action: .allow, source: .oneTimeDecision, reason: ""))
        }
        let result = try await decoded.report(on: [flow("a.example.com"), flow("b.example.com", direction: .incoming), flow("c.example")])
        #expect(result.map(\.id) == [0, 2])
        #expect(result.map(\.entry) == ["*.example.com", "203.0.113.0/24"])
        list.status = .on
        #expect(Fx.engine([], blocklists: [list]).evaluate(Fx.req()).action == .deny)
    }

    @Test func prefixIndexAgreesWithLinearScan() throws {
        let first = Fx.blocklist(["0.0.0.0/0", "10.1.0.0/16", "10.1.2.0/25", "::/0", "2001:db8::/32"])
        let second = Fx.blocklist(["10.1.0.0/16", "10.0.0.0/8", "2001:db8:8000::/33", "2001:db8::2/127"])
        let lists = [first, second]
        let index = BlocklistIndex(lists: lists)
        for ip in ["192.0.2.1", "10.1.3.4", "::ffff:10.1.2.1", "10.1.2.128", "10.2.0.1", "::1", "2001:db8::3", "2001:db8:8000::2"] {
            let address = try #require(IPAddress(ip))
            var best: (UUID, CIDR)?
            for list in lists {
                for entry in list.entries {
                    let range = try #require(CIDR(entry.value))
                    if range.contains(address), range.prefixLength > (best?.1.prefixLength ?? -1) { best = (list.id, range) }
                }
            }
            let hit = try #require(index.match(host: nil, ip: ip))
            #expect(hit.listID == best?.0 && hit.entry == best?.1.description)
        }
    }
}
