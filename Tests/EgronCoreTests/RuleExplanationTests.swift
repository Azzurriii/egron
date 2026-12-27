import Foundation
import Testing
@testable import EgronCore

@Suite("Rule explanations") struct RuleExplanationTests {
    @Test func priorityThenSpecificityThenActionRegardlessOfOrder() {
        var priority = Fx.rule(.allow)
        priority.isPriority = true
        let deny = Fx.rule(.deny, server: .host("wss-primary.slack.com"))
        let ask = Fx.rule(.ask, server: .host("wss-primary.slack.com"))
        let list = Fx.blocklist(["wss-primary.slack.com"])
        for rules in [[priority, ask, deny], [deny, priority, ask]] {
            let engine = Fx.engine(rules, blocklists: [list])
            let result = engine.explain(Fx.req(), now: Fx.t0)
            #expect(result.verdict == engine.evaluate(Fx.req(), now: Fx.t0))
            #expect(result.verdict.source == .rule(priority.id))
            #expect(result.next?.source == .rule(deny.id))
        }
    }

    @Test func userExceptionThenListThenBroadRule() {
        let broad = Fx.rule(.allow)
        let exception = Fx.rule(.allow, server: .domain("slack.com"), direction: .both)
        let list = Fx.blocklist(["*.slack.com"])
        let engine = Fx.engine([broad, exception], blocklists: [list])
        let result = engine.explain(Fx.req(), now: Fx.t0)
        #expect(result.verdict.source == .rule(exception.id))
        let without = Fx.engine([broad], blocklists: [list]).explain(Fx.req(), now: Fx.t0)
        #expect(result.next == without.verdict)
        #expect(without.verdict.source == .blocklist(id: list.id, entry: "*.slack.com"))
        #expect(without.next?.source == .rule(broad.id))
    }

    @Test func overlappingEntriesRemainInTheSameList() {
        let list = Fx.blocklist(["*.slack.com", "wss-primary.slack.com"])
        let engine = Fx.engine([Fx.rule(.allow)], blocklists: [list])
        let result = engine.explain(Fx.req(), now: Fx.t0)
        #expect(result.verdict.source == .blocklist(id: list.id, entry: "wss-primary.slack.com"))
        #expect(result.next?.source == .blocklist(id: list.id, entry: "*.slack.com"))
        #expect(engine.evaluate(Fx.req(), now: Fx.t0) == result.verdict)
    }

    @Test func fallbackUsesTheSameTimeZoneAndProfile() {
        let winner = Fx.rule(.deny, server: .host("wss-primary.slack.com"))
        var scheduled = Fx.rule(.allow)
        // Fx.t0 is Friday 08:00 UTC.
        scheduled.schedule = RuleSchedule(weekdays: [6], start: 10 * 60, end: 11 * 60)
        let other = RuleGroup(name: "Other")
        let hidden = Fx.rule(.deny, group: other)
        let expired = Fx.rule(.deny, lifetime: .until(Fx.t0.addingTimeInterval(-1)))
        var engine = Fx.engine([winner, expired, scheduled, hidden], groups: [Fx.group, other],
                               blocklists: [Fx.blocklist(["*.slack.com"])],
                               profile: Fx.profileAll, mode: .silentDeny)
        engine.timeZone = TimeZone(secondsFromGMT: 7200)!
        #expect(engine.explain(Fx.req(), now: Fx.t0).next?.source == .rule(scheduled.id))
        engine.timeZone = TimeZone(secondsFromGMT: 0)!
        #expect(engine.explain(Fx.req(), now: Fx.t0).next?.source == .modeDefault(.silentDeny))
    }

    @Test func incomingFallbackIgnoresBlocklistsAndUsesLocalOrProfileDefault() {
        let list = Fx.blocklist(["*.slack.com"])
        let profile = Profile(name: "Office", incomingDefault: .deny, enabledGroupIDs: [Fx.group.id],
                              enabledBlocklistIDs: [list.id])
        let engine = Fx.engine([Fx.rule(.allow, direction: .incoming)], blocklists: [list], profile: profile)
        let local = Fx.req(ip: "192.168.1.1", direction: .incoming)
        #expect(engine.explain(local, now: Fx.t0).next?.source == .localNetworkIncoming)
        let remote = engine.explain(Fx.req(direction: .incoming), now: Fx.t0)
        #expect(remote.next?.source == .incomingDefault)
        #expect(remote.next?.action == .deny)
    }

    @Test func unconditionalDecisionsAndDefaultsHaveNoAlternative() {
        var config = RuleEngine.Configuration(rules: [Fx.rule(.deny)], groups: [Fx.group], filterEnabled: false)
        #expect(RuleEngine(config, countryOf: nil).explain(Fx.req(), now: Fx.t0).next == nil)
        config.filterEnabled = true
        config.pause = FilterPause(until: nil, bootTime: Fx.t0)
        #expect(RuleEngine(config, countryOf: nil).explain(Fx.req(), now: Fx.t0).next == nil)
        config.pause = nil
        let configd = AppIdentity(name: "configd", path: "/usr/libexec/configd", signing: .apple)
        let dhcp = Fx.req(configd, port: 67, transport: .udp)
        #expect(RuleEngine(config, countryOf: nil).explain(dhcp, now: Fx.t0).next == nil)
        #expect(Fx.engine([]).explain(Fx.req(), now: Fx.t0).next == nil)
    }
}
