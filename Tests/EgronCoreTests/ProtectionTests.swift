import Foundation
import Testing
@testable import EgronCore

@Suite("Priority rules") struct PriorityRuleTests {
    private func priority(_ rule: Rule) -> Rule { var r = rule; r.isPriority = true; return r }

    @Test func aPriorityBroadAllowBeatsANarrowerBlocklistEntry() {
        let list = Fx.blocklist(["*.slack.com"])
        let allow = Fx.rule(.allow, app: .app(Fx.slack.ref()))
        #expect(Fx.engine([allow], blocklists: [list]).evaluate(Fx.req()).action == .deny)
        let verdict = Fx.engine([priority(allow)], blocklists: [list]).evaluate(Fx.req())
        #expect(verdict.action == .allow && verdict.matchedRuleID == allow.id)
    }

    @Test func aPriorityDenyBeatsAMoreSpecificAllow() {
        let deny = priority(Fx.rule(.deny))
        let allow = Fx.rule(.allow, app: .app(Fx.slack.ref()), server: .host("wss-primary.slack.com"), port: .single(443))
        #expect(Fx.engine([deny, allow]).evaluate(Fx.req()).matchedRuleID == deny.id)
    }

    @Test func betweenPriorityRulesTheUsualOrderApplies() {
        let broad = priority(Fx.rule(.deny))
        let narrow = priority(Fx.rule(.allow, server: .domain("slack.com")))
        #expect(Fx.engine([broad, narrow]).evaluate(Fx.req()).matchedRuleID == narrow.id)
        let tie = priority(Fx.rule(.deny, server: .domain("slack.com"), created: Fx.t0.addingTimeInterval(-60)))
        #expect(Fx.engine([narrow, tie]).evaluate(Fx.req()).matchedRuleID == tie.id)   // deny wins a tie
    }

    @Test func rulesSavedBeforePriorityDecodeAsOrdinaryRules() throws {
        let rule = priority(Fx.rule(.allow, server: .domain("slack.com")))
        let data = try JSONEncoder().encode(rule)
        #expect(try JSONDecoder().decode(Rule.self, from: data).isPriority)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["isPriority"] = nil
        let old = try JSONDecoder().decode(Rule.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(!old.isPriority && old.id == rule.id && old.condition == rule.condition)
    }

    @Test func priorityChangesTheCompiledEngine() {
        let rule = Fx.rule(.allow)
        let plain = RuleEngine.Configuration(rules: [rule], groups: [Fx.group])
        let raised = RuleEngine.Configuration(rules: [priority(rule)], groups: [Fx.group])
        #expect(plain.fingerprint != raised.fingerprint)
    }

    @Test func aPriorityRuleIsNeverRedundantToAnOrdinaryOne() {
        let broad = Fx.rule(.allow)
        let narrow = priority(Fx.rule(.allow, server: .domain("slack.com")))
        #expect(!RuleAnalyzer.covers(broad, narrow))
        #expect(RuleAnalyzer.covers(priority(broad), Fx.rule(.allow, server: .domain("slack.com"))))
        let suggestions = RuleAnalyzer.suggestions(rules: [broad, narrow], groups: [Fx.group], now: Fx.t0, appInstalled: { _ in true })
        #expect(suggestions.isEmpty)
    }
}

@Suite("Programs pinned by path") struct PinnedProgramTests {
    private static let built = "1111111111111111111111111111111111111111"
    private static let rebuilt = "2222222222222222222222222222222222222222"

    private func tool(_ hash: String?) -> AppIdentity {
        AppIdentity(name: "node", path: "/opt/homebrew/bin/node", signing: CodeSigning(kind: .adHoc, cdhash: hash))
    }

    @Test func aPathRefIsPinnedToTheCodeThatRan() {
        let ref = tool(Self.built).ref()
        #expect(ref.identifyBy == .path && ref.pinnedHash == Self.built)
        #expect(Fx.slack.ref().pinnedHash == nil)   // identified by signature
        #expect(tool(nil).ref().pinnedHash == nil)  // unsigned: nothing to pin
    }

    @Test func aPinnedRefMatchesOnlyThatBuild() {
        let ref = tool(Self.built).ref()
        #expect(ref.matches(tool(Self.built)))
        #expect(!ref.matches(tool(Self.rebuilt)) && !ref.matches(tool(nil)))
        #expect(ref.isChangedProgram(tool(Self.rebuilt)) && !ref.isChangedProgram(tool(Self.built)))
        var any = ref
        any.pinnedHash = nil
        #expect(any.matches(tool(Self.rebuilt)) && !any.isChangedProgram(tool(Self.rebuilt)))
    }

    @Test func aReplacedProgramFallsToTheModeAndSaysWhy() {
        let allow = Fx.rule(.allow, app: .app(tool(Self.built).ref()))
        let engine = Fx.engine([allow], mode: .silentDeny)
        #expect(engine.evaluate(Fx.req(tool(Self.built))).matchedRuleID == allow.id)
        let verdict = engine.evaluate(Fx.req(tool(Self.rebuilt)))
        #expect(verdict.action == .deny && verdict.source == .modeDefault(.silentDeny))
        #expect(verdict.reason.hasPrefix("The program changed since its rule was made."))
        #expect(!engine.evaluate(Fx.req(Fx.slack)).reason.contains("changed"))
    }

    @Test func refsSavedBeforePinningMatchAnyBuild() throws {
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(tool(Self.built).ref())) as? [String: Any])
        object["pinnedHash"] = nil
        let old = try JSONDecoder().decode(AppRef.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.pinnedHash == nil && old.matches(tool(Self.rebuilt)))
    }

    @Test func tidyUpListsRulesWhoseProgramChangedOnDisk() {
        let rule = Fx.rule(.allow, app: .app(tool(Self.built).ref()))
        let changed = RuleAnalyzer.suggestions(rules: [rule], groups: [Fx.group], now: Fx.t0, appInstalled: { _ in true }, codeHash: { _ in Self.rebuilt })
        #expect(changed.map(\.kind) == [.programChanged])
        #expect(RuleAnalyzer.suggestions(rules: [rule], groups: [Fx.group], now: Fx.t0, appInstalled: { _ in true }, codeHash: { _ in Self.built }).isEmpty)
    }

    @Test func aRuleForOneBuildDoesNotCoverOneForAnother() {
        let first = Fx.rule(.allow, app: .app(tool(Self.built).ref()))
        let second = Fx.rule(.allow, app: .app(tool(Self.rebuilt).ref()), server: .domain("example.com"))
        #expect(!RuleAnalyzer.covers(first, second))
    }

    private static let agentPath = "/System/Volumes/Preboot/Cryptexes/App/usr/libexec/PasswordBreachAgent"
    private func agent(_ hash: String, kind: CodeSigning.Kind = .appleSystem, id: String = "com.apple.PasswordBreachAgent",
                       path: String = agentPath) -> AppIdentity {
        AppIdentity(name: "PasswordBreachAgent", path: path, signing: CodeSigning(kind: kind, cdhash: hash, identifier: id))
    }

    @Test func anAppleProgramIsPinnedToItsSigningIdentityAndKeepsItsRuleAcrossUpdates() {
        let ref = agent(Self.built).ref()
        #expect(ref.identifyBy == .path && ref.pinnedHash == nil && ref.appleSigningID == "com.apple.PasswordBreachAgent")
        #expect(ref.matches(agent(Self.built)) && ref.matches(agent(Self.rebuilt)) && !ref.isChangedProgram(agent(Self.rebuilt)))
        #expect(!ref.matches(agent(Self.rebuilt, kind: .adHoc)) && !ref.matches(agent(Self.rebuilt, kind: .developerID)))
        #expect(!ref.matches(agent(Self.rebuilt, kind: .unsigned)) && !ref.matches(agent(Self.rebuilt, id: "com.apple.curl")))
        #expect(!ref.matches(agent(Self.built, path: "/tmp/PasswordBreachAgent")))

        let allow = Fx.rule(.allow, app: .app(ref))
        #expect(Fx.engine([allow], mode: .silentDeny).evaluate(Fx.req(agent(Self.rebuilt))).matchedRuleID == allow.id)
        #expect(RuleAnalyzer.suggestions(rules: [allow], groups: [Fx.group], now: Fx.t0, appInstalled: { _ in true },
                                         codeHash: { _ in Self.rebuilt }).isEmpty)
        #expect(!RuleAnalyzer.covers(allow, Fx.rule(.allow, app: .app(tool(Self.built).ref()), server: .domain("example.com"))))
    }

    @Test func aDeveloperIDProgramWithoutABundleStaysPinnedToItsBuild() {
        let ref = agent(Self.built, kind: .developerID).ref()
        #expect(ref.pinnedHash == Self.built && ref.appleSigningID == nil)
    }

    @Test func codeHashesAreReadFromTheKernelAndFromFiles() throws {
        let running = try #require(AppIdentityResolver.runningCodeHash(pid: getpid()))
        #expect(running.count == 40 && running.allSatisfy(\.isHexDigit))
        let file = try #require(AppIdentityResolver.codeHash(executablePath: "/usr/bin/true"))
        #expect(file.count == 40)
        #expect(AppIdentityResolver.codeHash(executablePath: "/nonexistent/egron-test") == nil)
        let signing = AppIdentityResolver.fileSigning(executablePath: "/usr/bin/true")
        #expect(signing.kind == .appleSystem && signing.identifier == "com.apple.true" && signing.cdhash == file)
        #expect(AppIdentityResolver().runningIdentity(pid: getpid())?.signing.cdhash == running)
    }
}

@Suite("Pause") struct PauseTests {
    @Test func aPauseAllowsEverythingUntilItEnds() {
        let deny = Fx.rule(.deny)
        let until = Fx.t0.addingTimeInterval(900)
        var config = RuleEngine.Configuration(rules: [deny], groups: [Fx.group], blocklists: [Fx.blocklist(["*.slack.com"])], mode: .silentDeny)
        config.pause = FilterPause(until: until, bootTime: Fx.t0.addingTimeInterval(-3600))
        let engine = RuleEngine(config, countryOf: nil)
        let paused = engine.evaluate(Fx.req(), now: Fx.t0)
        #expect(paused.action == .allow && paused.source == .paused)
        #expect(engine.evaluate(Fx.req(), now: until).action == .deny)
    }

    @Test func aPauseUntilRestartEndsWithTheBootItBeganIn() {
        let boot = Fx.t0.addingTimeInterval(-3600)
        let pause = FilterPause(until: nil, bootTime: boot)
        #expect(pause.isActive(at: .distantFuture))
        #expect(pause.isCurrent(at: Fx.t0, boot: boot.addingTimeInterval(0.5)))
        #expect(!pause.isCurrent(at: Fx.t0, boot: boot.addingTimeInterval(600)))
        #expect(!FilterPause(until: Fx.t0, bootTime: boot).isCurrent(at: Fx.t0, boot: boot))
    }

    @Test func theFilterSwitchStillComesFirst() {
        var config = RuleEngine.Configuration(groups: [Fx.group], filterEnabled: false)
        config.pause = FilterPause(until: nil)
        #expect(RuleEngine(config, countryOf: nil).evaluate(Fx.req()).source == .filterDisabled)
    }

    @Test func pauseTravelsWithTheConfiguration() throws {
        var config = RuleEngine.Configuration(groups: [Fx.group])
        let before = config.fingerprint
        config.pause = FilterPause(until: Fx.t0, bootTime: Fx.t0.addingTimeInterval(-60))
        #expect(config.fingerprint != before)
        let decoded = try JSONDecoder().decode(RuleEngine.Configuration.self, from: JSONEncoder().encode(config))
        #expect(decoded.pause == config.pause)
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
        object["pause"] = nil
        #expect(try JSONDecoder().decode(RuleEngine.Configuration.self, from: JSONSerialization.data(withJSONObject: object)).pause == nil)
    }

    /// `kern.boottime`, which unlike `systemUptime` also counts time asleep, so it stays put while the Mac runs.
    @Test func bootTimeIsInThePastAndStable() {
        let boot = SystemBoot.time()
        #expect(boot < Date() && abs(SystemBoot.time().timeIntervalSince(boot)) < 1)
        #expect(FilterPause(until: nil, bootTime: boot).isSameBoot(SystemBoot.time()))
    }
}
