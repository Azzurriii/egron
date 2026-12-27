import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor
@Suite("Apple Services group") struct AppleServicesModelTests {
    func model(_ store: Store) -> AppModel {
        let m = AppModel(store: store)
        m.watchesNetwork = false; m.loginItem = NoLoginItem()
        return m
    }

    @Test func aNewInstallGetsTheGroupOnWithoutBeingAsked() async throws {
        let store = try Store(location: .memory)
        let m = model(store)
        await m.start()
        #expect(m.groups.map(\.name) == ["My Rules", "Apple Services"])
        #expect(m.rules.map(\.id) == [AppleServices.ruleID] && m.rules[0].condition.app == .appleServices)
        #expect(m.activeProfile?.enabledGroupIDs.contains(AppleServices.groupID) == true)
        #expect(!m.appleServicesOfferPending)
        #expect(m.defaultGroup?.name == "My Rules")
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(again.groups.count == 2 && again.rules.count == 1 && !again.appleServicesOfferPending)
        await again.stop()
    }

    /// A store as an earlier version left it: "My Rules", a rule and a profile, no Apple Services.
    func existingUserStore() async throws -> Store {
        let store = try Store(location: .memory)
        let g = RuleGroup(name: "My Rules")
        let other = RuleGroup(name: "Work", sortOrder: 1)
        try await store.save(groups: [g, other])
        try await store.save(rules: [Rule(action: .deny, condition: RuleCondition(server: .domain("ads.example")), groupID: g.id)])
        try await store.save(profiles: [Profile(name: "Default", isFallback: true, enabledGroupIDs: [g.id, other.id]),
                                        Profile(name: "Travel", enabledGroupIDs: [g.id], sortOrder: 1)])
        return store
    }

    @Test func anExistingUserIsOfferedOnceAndAcceptingTurnsItOnEverywhere() async throws {
        let store = try await existingUserStore()
        let m = model(store)
        await m.start()
        #expect(m.appleServicesOfferPending && !m.hasAppleServices && m.groups.count == 2)
        m.acceptAppleServicesOffer()
        #expect(!m.appleServicesOfferPending && m.hasAppleServices)
        #expect(m.profiles.allSatisfy { $0.enabledGroupIDs.contains(AppleServices.groupID) })
        let apsd = AppIdentity(name: "apsd", path: "/System/Library/PrivateFrameworks/ApplePushService.framework/apsd", signing: .apple)
        let request = ConnectionRequest(app: apsd, host: "courier.push.apple.com", ip: nil, port: 5223)
        #expect(RuleEngine(m.engineConfiguration, countryOf: nil).evaluate(request).source == .rule(AppleServices.ruleID))
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(!again.appleServicesOfferPending && again.hasAppleServices)
        #expect(again.profiles.allSatisfy { $0.enabledGroupIDs.contains(AppleServices.groupID) })
        await again.stop()
    }

    @Test func decliningIsRemembered() async throws {
        let store = try await existingUserStore()
        let m = model(store)
        await m.start()
        m.declineAppleServicesOffer()
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(!again.appleServicesOfferPending && !again.hasAppleServices && again.groups.count == 2)
        await again.stop()
    }

    @Test func theBuiltInRuleSurvivesTheEditorAndCanBeNarrowed() async throws {
        let m = model(try Store(location: .memory))
        await m.start()
        let original = try #require(m.rule(id: AppleServices.ruleID))
        guard case .success(let unchanged) = RuleDraft(rule: original).build() else { Issue.record("draft did not build"); return }
        #expect(unchanged.condition == original.condition && unchanged.condition.app == .appleServices)

        var draft = RuleDraft(rule: original)
        draft.serverKind = .domain; draft.serverText = "icloud.com"
        guard case .success(let narrowed) = draft.build() else { Issue.record("narrowed draft did not build"); return }
        m.updateRule(narrowed)
        #expect(m.lastError == nil)
        #expect(m.rule(id: AppleServices.ruleID)?.condition.server == .domain("icloud.com"))
        #expect(m.rule(id: AppleServices.ruleID)?.condition.app == .appleServices)
        await m.stop()
    }

    @Test func deletingTheGroupDoesNotBringTheOfferBack() async throws {
        let store = try Store(location: .memory)
        let m = model(store)
        await m.start()
        #expect(m.deleteGroup(AppleServices.groupID))
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(!again.appleServicesOfferPending && !again.hasAppleServices)
        await again.stop()
    }

    @Test func onlyAppleDomainsIsOffByDefaultAndSurvivesTheEditorAndAReload() async throws {
        let store = try Store(location: .memory)
        let m = model(store)
        await m.start()
        let original = try #require(m.rule(id: AppleServices.ruleID))
        #expect(original.condition.server == .any && m.canLimitToAppleDomains(original))

        m.setOnlyAppleDomains(AppleServices.ruleID, true)
        let narrowed = try #require(m.rule(id: AppleServices.ruleID))
        #expect(narrowed.condition.server == .appleDomains && m.lastError == nil)
        // Saving from the editor (a notes change) keeps the restriction.
        var draft = RuleDraft(rule: narrowed)
        #expect(draft.serverKind == .appleDomains)
        draft.notes = "Edited"
        guard case .success(let edited) = draft.build() else { Issue.record("draft did not build"); return }
        m.updateRule(edited)
        #expect(m.rule(id: AppleServices.ruleID)?.condition.server == .appleDomains)
        let request = ConnectionRequest(app: AppIdentity(name: "apsd", path: "/System/Library/PrivateFrameworks/ApplePushService.framework/apsd",
                                                         signing: .apple), host: "example.com", ip: "203.0.113.5", port: 443)
        #expect(RuleEngine(m.engineConfiguration, countryOf: nil).evaluate(request).source != .rule(AppleServices.ruleID))
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(again.rule(id: AppleServices.ruleID)?.condition.server == .appleDomains)
        again.setOnlyAppleDomains(AppleServices.ruleID, false)
        #expect(again.rule(id: AppleServices.ruleID)?.condition.server == .any)
        await again.stop()
    }

    @Test func aRuleNarrowedToAnotherServerCannotBeSwitched() async throws {
        let m = model(try Store(location: .memory))
        await m.start()
        var r = try #require(m.rule(id: AppleServices.ruleID))
        r.condition.server = .domain("icloud.com")
        m.updateRule(r)
        #expect(!m.canLimitToAppleDomains(r))
        m.setOnlyAppleDomains(r.id, true)
        #expect(m.rule(id: r.id)?.condition.server == .domain("icloud.com"))
        await m.stop()
    }
}
