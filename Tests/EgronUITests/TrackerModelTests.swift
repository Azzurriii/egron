import Foundation
import Testing
import EgronCore
@testable import EgronUI

/// Uses the bundled `Resources/Trackers/trackers.json`, the file the app ships.
@MainActor
@Suite("Known Trackers, subscriptions and the Trackers report") struct TrackerModelTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let catalog = (try? TrackerCatalog(url: root.appendingPathComponent("Resources/Trackers/trackers.json"))) ?? .empty

    func model(_ store: Store) -> AppModel {
        let m = AppModel(store: store)
        m.watchesNetwork = false; m.loginItem = NoLoginItem()
        m.trackerCatalog = Self.catalog
        return m
    }

    /// A store as an earlier version left it: a group, a rule and two profiles, no Known Trackers.
    func existingUserStore() async throws -> Store {
        let store = try Store(location: .memory)
        let g = RuleGroup(name: "My Rules")
        try await store.save(groups: [g])
        try await store.save(rules: [Rule(action: .deny, condition: RuleCondition(server: .domain("ads.example")), groupID: g.id)])
        try await store.save(profiles: [Profile(name: "Default", isFallback: true, enabledGroupIDs: [g.id]),
                                        Profile(name: "Travel", enabledGroupIDs: [g.id], sortOrder: 1)])
        try await store.setSetting(StoreKey.appleServicesOffered, "1")
        return store
    }

    // MARK: - Known Trackers

    @Test func aNewInstallStartsWithTrackersOffAndIsAsked() async throws {
        let store = try Store(location: .memory)
        let m = model(store)
        await m.start()
        #expect(m.trackerListOfferPending && !m.hasTrackerList)
        #expect(m.activeProfile?.enabledBlocklistIDs.isEmpty == true)
        await m.flushPersistence(); await m.stop()

        // Quit before answering: it is still asked.
        let again = model(store)
        await again.start()
        #expect(again.trackerListOfferPending && !again.hasTrackerList)
        await again.stop()
    }

    @Test func aNewInstallThatAcceptsBlocksKnownTrackers() async throws {
        let store = try Store(location: .memory)
        let m = model(store)
        await m.start()
        m.acceptTrackerListOffer()
        #expect(m.trackerList?.isEnabled == true)
        #expect(m.activeProfile?.enabledBlocklistIDs.contains(TrackerCatalog.listID) == true)
        let request = ConnectionRequest(app: T.slack, host: "api.mixpanel.com", ip: nil, port: 443)
        #expect(RuleEngine(m.engineConfiguration, countryOf: nil).evaluate(request).matchedBlocklistID == TrackerCatalog.listID)
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(again.blocklists.count == 1 && !again.trackerListOfferPending)
        await again.stop()
    }

    @Test func aNewInstallThatDeclinesIsNotAskedAgain() async throws {
        let store = try Store(location: .memory)
        let m = model(store)
        await m.start()
        m.declineTrackerListOffer()
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(!again.trackerListOfferPending && !again.hasTrackerList)
        await again.stop()
    }

    @Test func anExistingUserIsOfferedOnceAndCanSayYes() async throws {
        let store = try await existingUserStore()
        let m = model(store)
        await m.start()
        #expect(m.trackerListOfferPending && !m.hasTrackerList)
        m.acceptTrackerListOffer()
        #expect(!m.trackerListOfferPending && m.trackerList?.isEnabled == true)
        #expect(m.profiles.allSatisfy { $0.enabledBlocklistIDs.contains(TrackerCatalog.listID) })
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(!again.trackerListOfferPending && again.hasTrackerList)
        await again.stop()
    }

    @Test func decliningIsRememberedAndTheSwitchCanAddItLater() async throws {
        let store = try await existingUserStore()
        let m = model(store)
        await m.start()
        m.declineTrackerListOffer()
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        #expect(!again.trackerListOfferPending && !again.hasTrackerList)
        again.setTrackerListEnabled(true)
        #expect(again.trackerList?.isEnabled == true)
        again.removeBlocklist(TrackerCatalog.listID)
        #expect(again.hasTrackerList, "the built-in list is turned off, never removed")
        await again.stop()
    }

    @Test func anUpdatedCatalogRefreshesTheListAndKeepsTheUsersChoices() async throws {
        let store = try Store(location: .memory)
        var old = Self.catalog.makeList(enabled: false, updatedAt: Date(timeIntervalSince1970: 0), sortOrder: 3)
        old.source = .builtIn(version: 0)
        old.entries = [BlocklistEntry("*.retired-tracker.example")!]
        try await store.save(blocklist: old)
        try await store.setSetting(StoreKey.trackerListOffered, "1")
        let m = model(store)
        await m.start()
        let list = try #require(m.trackerList)
        #expect(list.source == .builtIn(version: Self.catalog.version) && !list.isEnabled && list.sortOrder == 3)
        #expect(Set(list.entries.map(\.value)) == Set(Self.catalog.blocklistEntries.map(\.value)))
        #expect(list.updatedAt > Date(timeIntervalSince1970: 0))
        await m.stop()
    }

    /// The bundled file changed but its `version` was not raised: the installed list still takes the new entries.
    @Test func aCatalogChangedWithoutANewVersionStillRefreshesTheList() async throws {
        let store = try Store(location: .memory)
        var old = Self.catalog.makeList(enabled: true, updatedAt: Date(timeIntervalSince1970: 0), sortOrder: 0)
        old.entries.removeLast()
        old.entries.append(BlocklistEntry("*.retired-tracker.example")!)
        try await store.save(blocklist: old)
        try await store.setSetting(StoreKey.trackerListOffered, "1")
        let m = model(store)
        await m.start()
        let list = try #require(m.trackerList)
        #expect(Set(list.entries) == Set(Self.catalog.blocklistEntries) && list.updatedAt > Date(timeIntervalSince1970: 0))
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        await again.start()
        // Compared loosely: a date loses its last digits when it is saved.
        let reloaded = try #require(again.trackerList)
        #expect(abs(reloaded.updatedAt.timeIntervalSince(list.updatedAt)) < 0.001, "the same catalog changes nothing")
        await again.stop()
    }

    /// The engine uses a list only when the active profile has it, so that is what "on" must mean in Settings.
    @Test func theSwitchFollowsTheActiveProfile() async throws {
        let m = model(try await existingUserStore())
        await m.start()
        m.declineTrackerListOffer()
        #expect(!m.isTrackerListBlocking)
        m.setTrackerListEnabled(true)
        let active = try #require(m.activeProfile), other = try #require(m.profiles.first { $0.id != active.id })
        #expect(m.isTrackerListBlocking && m.profiles.allSatisfy { $0.enabledBlocklistIDs.contains(TrackerCatalog.listID) })

        m.setBlocklist(TrackerCatalog.listID, enabled: false, in: active.id)
        m.setBlocklist(TrackerCatalog.listID, enabled: false, in: other.id)
        #expect(m.trackerList?.isEnabled == true && !m.isTrackerListBlocking, "turned on, but this profile leaves it out")
        m.setTrackerListEnabled(true)
        #expect(m.isTrackerListBlocking)
        #expect(m.profiles.first { $0.id == other.id }?.enabledBlocklistIDs.contains(TrackerCatalog.listID) == false, "other profiles keep their choice")

        m.setTrackerListEnabled(false)
        #expect(!m.isTrackerListBlocking && m.trackerList?.isEnabled == false)
        await m.stop()
    }

    // MARK: - Subscriptions

    @Test func aLargeDropNeedsApprovalAndKeepsTheOldValidatorUntilAccepted() async throws {
        let store = try Store(location: .memory)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let url = try #require(URL(string: "https://lists.example/ads.txt"))
        func entries(_ count: Int) -> BlocklistParser.Result {
            BlocklistParser.parse((0..<count).map { "ads\($0).example" }.joined(separator: "\n"))
        }
        var list = Blocklist(name: "Ads", source: .remote(url: url), entries: entries(11).entries, updatedAt: now)
        list.checkedAt = now
        list.eTag = "\"old\""
        try await store.save(blocklist: list)
        let m = model(store)
        m.clock = { now }
        await m.start()
        let i = try #require(m.blocklists.firstIndex { $0.id == list.id })
        let original = m.blocklists[i].entries
        let update = BlocklistDownload.Update.downloaded(entries(5), eTag: "\"new\"")
        let checked = now.addingTimeInterval(60)
        m.apply(.success(update), toListAt: i, at: checked)
        #expect(m.blocklists[i].lastError != nil && m.blocklists[i].checkedAt == checked)
        #expect(m.blocklists[i].version == list.version && m.blocklists[i].eTag == list.eTag)
        #expect(BlocklistDownload.isDue(m.blocklists[i], now: checked.addingTimeInterval(3600)))
        m.apply(.success(update), toListAt: i, at: checked) { _, _ in false }
        #expect(m.blocklists[i].entries == original)
        m.apply(.success(update), toListAt: i, at: checked) { current, count in
            current.id == list.id && current.entryCount == 11 && count == 5
        }
        #expect(m.blocklists[i].entryCount == 5 && m.blocklists[i].eTag == "\"new\"")
        #expect(m.blocklists[i].lastError == nil)
        m.apply(.success(.downloaded(entries(1), eTag: nil)), toListAt: i, at: checked.addingTimeInterval(60))
        #expect(m.blocklists[i].entryCount == 1, "Small lists can fluctuate freely")
        await m.flushPersistence()
        await m.stop()
    }

    @Test func aDownloadReplacesEntriesOnlyWhenTheyChangeAndAFailureKeepsThem() async throws {
        let store = try Store(location: .memory)
        let url = URL(string: "https://lists.example/ads.txt")!
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var list = Blocklist(name: "ads.txt", source: .remote(url: url), entries: BlocklistParser.parse("a.example\nb.example").entries, updatedAt: t0)
        list.checkedAt = t0
        try await store.save(blocklist: list)
        // The clock keeps the list from being due, so start() does not download it for real.
        let m = model(store)
        m.clock = { t0 }
        await m.start()
        let i = try #require(m.blocklists.firstIndex { $0.id == list.id })

        m.apply(.success(.downloaded(BlocklistParser.parse("b.example\na.example\nnot a domain"), eTag: "\"v1\"")), toListAt: i, at: t0.addingTimeInterval(60))
        #expect(m.blocklists[i].updatedAt == t0, "same entries, so the filter is not sent the list again")
        #expect(m.blocklists[i].checkedAt == t0.addingTimeInterval(60) && m.blocklists[i].skippedLines == 1)

        m.apply(.failure(BlocklistDownload.Failure.http(503)), toListAt: i, at: t0.addingTimeInterval(120))
        #expect(m.blocklists[i].entries.count == 2 && m.blocklists[i].updatedAt == t0)
        #expect(m.blocklists[i].lastError == BlocklistDownload.Failure.http(503).localizedDescription)
        #expect(m.blocklists[i].statusTitle == "Update failed")

        m.apply(.success(.notModified), toListAt: i, at: t0.addingTimeInterval(150))
        #expect(m.blocklists[i].checkedAt == t0.addingTimeInterval(150) && m.blocklists[i].lastError == nil)
        #expect(m.blocklists[i].updatedAt == t0 && m.blocklists[i].eTag == "\"v1\"")
        #expect(m.blocklists[i].entries.count == 2 && m.blocklists[i].skippedLines == 1)

        m.apply(.success(.downloaded(BlocklistParser.parse("c.example"), eTag: nil)), toListAt: i, at: t0.addingTimeInterval(180))
        #expect(m.blocklists[i].entries.map(\.value) == ["c.example"] && m.blocklists[i].updatedAt == t0.addingTimeInterval(180))
        #expect(m.blocklists[i].lastError == nil)
        await m.flushPersistence(); await m.stop()

        let again = model(store)
        again.clock = { t0.addingTimeInterval(180) }
        await again.start()
        let saved = try #require(again.blocklists.first { $0.id == list.id })
        #expect(saved.eTag == nil)
        #expect(saved.entries.map(\.value) == ["c.example"] && saved.remoteURL == url && saved.checkedAt == t0.addingTimeInterval(180))
        await again.stop()
    }

    // MARK: - Report

    func reportModel() -> AppModel {
        let m = T.model()
        m.trackerCatalog = Self.catalog
        m.handle(.opened(T.flow(T.slack, host: "api.mixpanel.com", ip: "203.0.113.1", count: 3)))
        m.handle(.opened(T.flow(T.slack, host: "www.google-analytics.com", ip: "203.0.113.2", action: .deny, count: 2)))
        m.handle(.opened(T.flow(T.slack, host: "api.onesignal.com", ip: "203.0.113.5")))
        m.handle(.opened(T.flow(T.browser, host: "ssl.google-analytics.com", ip: "203.0.113.3")))
        m.handle(.opened(T.flow(T.browser, host: "www.site.example", ip: "203.0.113.4", count: 9)))
        m.handle(.opened(T.flow(T.browser, host: "crashlytics.com", ip: "203.0.113.6", ago: 3 * 86_400)))
        m.refreshConnections()
        return m
    }

    @Test func theReportGroupsTrackersByAppAndCompany() throws {
        let m = reportModel()
        let day = m.trackerReport(range: .h24)
        #expect(day.apps.map(\.app.name) == ["Slack", "Browser"])
        let slack = try #require(day.apps.first)
        #expect(slack.contacts.map(\.host) == ["api.mixpanel.com", "www.google-analytics.com", "api.onesignal.com"])
        #expect(slack.allowed == 4 && slack.blocked == 2 && slack.trackerCount == 3)
        #expect(slack.companies == ["Google", "Mixpanel", "OneSignal"])
        let google = try #require(day.companies.first { $0.company == "Google" })
        #expect(google.appCount == 2 && google.connections == 3 && google.blocked == 2)
        #expect(day.companies.map(\.company) == ["Google", "Mixpanel", "OneSignal"], "most connections first, then by name")

        let all = m.trackerReport(range: .all)
        #expect(all.apps.first { $0.app.id == T.browser.id }?.contacts.map(\.host).sorted() == ["crashlytics.com", "ssl.google-analytics.com"])
        #expect(all.companies.first { $0.company == "Google" }?.trackers == ["Crashlytics", "Google Analytics"])
    }

    @Test func theSwitchBlocksAnAppsTrackersExceptNeededOnes() throws {
        let m = reportModel()
        #expect(m.trackerBlocking(for: T.slack) == TrackerBlocking(blockable: 2, blocked: 0, needed: ["OneSignal"]))
        m.setTrackersBlocked(true, for: T.slack)
        #expect(m.trackerBlocking(for: T.slack).isOn)
        let group = try #require(m.group(id: AppModel.blockedTrackersGroupID))
        #expect(group.name == "Blocked Trackers" && m.profiles.allSatisfy { $0.enabledGroupIDs.contains(group.id) })
        let made = m.rules.filter { $0.groupID == group.id }
        #expect(Set(made.map(\.condition.server)) == [.domain("api.mixpanel.com"), .domain("google-analytics.com")])
        #expect(made.allSatisfy { $0.action == .deny && $0.condition.app == .app(T.slack.ref()) })

        let engine = RuleEngine(m.engineConfiguration, countryOf: nil)
        #expect(engine.evaluate(ConnectionRequest(app: T.slack, host: "api.mixpanel.com", ip: nil, port: 443)).action == .deny)
        #expect(engine.evaluate(ConnectionRequest(app: T.slack, host: "api.onesignal.com", ip: nil, port: 443)).matchedRuleID == nil)
        #expect(engine.evaluate(ConnectionRequest(app: T.browser, host: "ssl.google-analytics.com", ip: nil, port: 443)).matchedRuleID == nil)

        m.setTrackersBlocked(true, for: T.slack)
        #expect(m.rules.filter { $0.groupID == group.id }.count == 2, "turning it on twice adds nothing")
        m.setTrackersBlocked(false, for: T.slack)
        #expect(m.rules.allSatisfy { $0.groupID != group.id } && !m.trackerBlocking(for: T.slack).isOn)
    }

    /// A tracker kept off Known Trackers (its domain also serves the vendor's sign-in) still shows in the report,
    /// and the switch blocks it for the one app.
    @Test func theSwitchAlsoBlocksTrackersKeptOffTheList() throws {
        let m = T.model()
        m.trackerCatalog = Self.catalog
        m.handle(.opened(T.flow(T.slack, host: "launches.appsflyer.com", ip: "203.0.113.7", count: 2)))
        m.refreshConnections()
        let slack = try #require(m.trackerReport(range: .h24).apps.first)
        #expect(slack.companies == ["AppsFlyer"] && slack.connections == 2)

        m.setTrackersBlocked(true, for: T.slack)
        #expect(m.rules.filter { $0.groupID == AppModel.blockedTrackersGroupID }.map(\.condition.server) == [.domain("appsflyer.com")])
        let engine = RuleEngine(m.engineConfiguration, countryOf: nil)
        #expect(engine.evaluate(ConnectionRequest(app: T.slack, host: "launches.appsflyer.com", ip: nil, port: 443)).action == .deny)
    }

    /// With the switch on, a tracker domain the app reaches later gets its rule too. A rule the user turned off stays off.
    @Test func aBlockedAppsNewTrackersAreBlockedToo() throws {
        let m = reportModel()
        let group = AppModel.blockedTrackersGroupID
        m.extendTrackerBlocks()
        #expect(m.rules.allSatisfy { $0.groupID != group }, "nothing happens for apps whose switch is off")

        m.setTrackersBlocked(true, for: T.slack)
        let mixpanel = try #require(m.rules.first { $0.groupID == group && $0.condition.server == .domain("api.mixpanel.com") })
        m.setRuleEnabled(mixpanel.id, false)
        m.handle(.opened(T.flow(T.slack, host: "api.amplitude.com", ip: "203.0.113.8")))
        m.handle(.opened(T.flow(T.browser, host: "api.amplitude.com", ip: "203.0.113.8")))
        m.refreshConnections()
        #expect(!m.trackerBlocking(for: T.slack).isOn)

        m.extendTrackerBlocks()
        let made = m.rules.filter { $0.groupID == group }
        #expect(Set(made.map(\.condition.server)) == [.domain("api.mixpanel.com"), .domain("google-analytics.com"), .domain("api.amplitude.com")])
        #expect(made.allSatisfy { $0.condition.app == .app(T.slack.ref()) }, "the browser's switch is off")
        #expect(m.rule(id: mixpanel.id)?.isEnabled == false)
        m.extendTrackerBlocks()
        #expect(m.rules.filter { $0.groupID == group }.count == 3)
    }
}

@MainActor struct ReportModeTests {
    @Test func reportModeSurvivesReimportAndRestartWithoutShippingEntries() async throws {
        let store = try Store(location: .memory)
        let model = TrackerModelTests().model(store)
        await model.start()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try "ads.example".write(to: file, atomically: true, encoding: .utf8)
        let list = try await model.importBlocklist(url: file, reportOnly: true)
        #expect(!model.engineConfiguration.blocklists.contains { $0.id == list.id })
        try "other.example".write(to: file, atomically: true, encoding: .utf8)
        _ = try await model.importBlocklist(url: file)
        await model.flushPersistence()
        await model.stop()
        let again = TrackerModelTests().model(store)
        await again.start()
        #expect(again.checkBlocklists("other.example") == .reported(list.id, list.name))
        again.toggleBlocklist(list.id)
        #expect(again.engineConfiguration.blocklists.contains { $0.id == list.id && $0.isEnabled })
        again.toggleBlocklist(list.id)
        #expect(again.blocklists.first { $0.id == list.id }?.status == .off)
        await again.stop()
    }
}
