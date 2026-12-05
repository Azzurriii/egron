import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor
@Suite("Apple Services group") struct AppleServicesModelTests {
    static let builtIn = AppleServices.rules(createdAt: .distantPast) + AppleServices.iCloudRules(createdAt: .distantPast)
    static let firstID = builtIn[0].id

    func model(_ store: Store) -> AppModel {
        let m = AppModel(store: store)
        m.watchesNetwork = false; m.loginItem = NoLoginItem()
        return m
    }

    @Test func aNewInstallGetsTheGroupOnWithoutBeingAsked() async throws {
        let store = try Store(location: .memory)
        let m = model(store)
        await m.start()
        #expect(m.groups.map(\.name) == ["My Rules", "Apple Services", "Apple iCloud"])
        #expect(m.rules.map(\.id) == Self.builtIn.map(\.id))
        #expect(m.activeProfile?.enabledGroupIDs.contains(AppleServices.groupID) == true)
        #expect(!m.appleServicesOfferPending)
        #expect(m.defaultGroup?.name == "My Rules")
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(again.groups.count == 3 && again.rules.count == Self.builtIn.count && !again.appleServicesOfferPending)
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
        #expect(RuleEngine(m.engineConfiguration).evaluate(request).action == .allow)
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

    @Test func aBuiltInRuleSurvivesTheEditor() async throws {
        let m = model(try Store(location: .memory))
        await m.start()
        for id in [Self.firstID, AppleServices.dnsRuleID] {
            let original = try #require(m.rule(id: id))
            guard case .success(let unchanged) = RuleDraft(rule: original).build() else { Issue.record("draft did not build"); return }
            #expect(unchanged.condition == original.condition)
        }
        await m.stop()
    }

    /// A store with the single rule earlier versions shipped.
    func legacyStore(enabled: Bool = true) async throws -> Store {
        let store = try await existingUserStore()
        let apple = AppleServices.group(sortOrder: 2)
        var rule = AppleServices.legacyRule(createdAt: .distantPast)
        rule.isEnabled = enabled
        try await store.save(groups: [apple])
        try await store.save(rules: [rule])
        try await store.save(profiles: [Profile(name: "Home", isFallback: true, enabledGroupIDs: [apple.id])])
        return store
    }

    @Test func theLegacyRuleIsReplacedOnce() async throws {
        let store = try await legacyStore()
        let m = model(store)
        await m.start()
        #expect(m.rule(id: AppleServices.legacyRuleID) == nil)
        #expect(Set(Self.builtIn.map(\.id)).isSubset(of: m.rules.map(\.id)))
        #expect(m.profiles.first { $0.name == "Home" }?.enabledGroupIDs.contains(AppleServices.iCloudGroupID) == true)
        let count = m.rules.count
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(again.rules.count == count && again.rule(id: AppleServices.legacyRuleID) == nil)
        await again.stop()
    }

    @Test func rulesAddedByHandAreNotDuplicated() async throws {
        let store = try await legacyStore()
        let mine = RuleGroup(name: AppleServices.iCloudGroupName, sortOrder: 3)
        let manual = Self.builtIn.filter { $0.id != AppleServices.dnsRuleID }.map { rule in
            Rule(action: .allow, condition: rule.condition,
                 groupID: rule.groupID == AppleServices.iCloudGroupID ? mine.id : rule.groupID)
        }
        try await store.save(groups: [mine])
        try await store.save(rules: manual)
        let m = model(store)
        await m.start()
        #expect(m.groups.filter { $0.name == AppleServices.iCloudGroupName }.map(\.id) == [mine.id])
        #expect(m.rules(in: mine).count == AppleServices.iCloudDomains.count)
        #expect(m.rules.filter { $0.groupID == AppleServices.groupID }.count == AppleServices.domains.count + 1)
        await m.stop()
    }

    @Test func aDisabledLegacyRuleIsLeftAlone() async throws {
        let m = model(try await legacyStore(enabled: false))
        await m.start()
        #expect(m.rule(id: AppleServices.legacyRuleID) != nil && m.rule(id: Self.firstID) == nil)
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
}
