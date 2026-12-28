import Foundation
import Testing
@testable import EgronCore
@testable import EgronUI

/// The network names and trackers shown in alerts and the Network Monitor, from the databases the app ships.
@MainActor
@Suite("Network names") struct NetworkNameTests {
    nonisolated static let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Resources")

    static func model() -> AppModel {
        let library = GeoIPLibrary(userFolder: URL(fileURLWithPath: "/nonexistent"),
                                   bundledFiles: ["asn", "country"].map { resources.appendingPathComponent("GeoIP/dbip-\($0)-lite.mmdb") },
                                   worldMap: .empty)
        let m = AppModel(store: try! Store(location: .memory), geoIP: library, alertQueue: AlertQueue())
        m.bootstrapDefaults()
        m.isLoaded = true
        m.attachGeoLibrary(library)
        m.trackerCatalog = TrackerModelTests.catalog
        return m
    }

    /// As the filter reports it: no location and no network.
    static func flow(_ app: AppIdentity, host: String?, ip: String) -> Connection {
        Connection(app: app, endpoint: Endpoint(host: host, ip: ip, port: 443, transport: .tcp),
                   verdict: Verdict(action: .allow, source: .modeDefault(.alert), reason: "test"))
    }

    @Test func alertsGetTheirNetworkAndLocation() throws {
        let m = Self.model()
        m.enqueueAlert(PendingAlert(app: T.slack, endpoint: Endpoint(host: nil, ip: "151.101.1.69", port: 443, transport: .tcp)))
        let endpoint = try #require(m.currentAlert?.endpoint)
        #expect(endpoint.network?.number == 54113)
        #expect(endpoint.localizedNetwork.hasSuffix("(AS54113)"))
        #expect(endpoint.geo?.countryCode.count == 2)
    }

    @Test func onlyHostsOnTheTrackerListAreCalledTrackers() {
        let catalog = TrackerModelTests.catalog
        #expect(catalog.listedTracker(host: "ssl.google-analytics.com") != nil)
        for host in ["www.example.com", "8.8.8.8", nil] as [String?] { #expect(catalog.listedTracker(host: host) == nil) }
        // Known to the catalog, but left off the list because apps need them or people sign in there.
        for tracker in catalog.trackers {
            for domain in tracker.offListDomains + (tracker.isNeeded ? tracker.domains : []) {
                #expect(catalog.listedTracker(host: domain) == nil, "\(domain)")
            }
        }
    }

    @Test func historyGetsItsNetworkFromTheDatabase() async throws {
        let m = Self.model()
        var old = Self.flow(T.slack, host: "dns.example", ip: "8.8.8.8")
        old.endpoint.geo = .local
        m.flows[old.id] = old
        m.refreshLocations()
        await m.locationRefresh?.value
        #expect(m.flows[old.id]?.endpoint.network?.number == 15169)
        #expect(m.flows[old.id]?.endpoint.geo?.countryCode == "US")
        #expect(m.dirtyFlowIDs.contains(old.id))
    }

    @Test func monitorShowsAndSortsNetworks() throws {
        let m = Self.model()
        m.handle(.opened(Self.flow(T.slack, host: "a.example", ip: "8.8.8.8")))
        m.handle(.opened(Self.flow(T.slack, host: "b.example", ip: "1.1.1.1")))
        m.handle(.opened(Self.flow(T.browser, host: "c.example", ip: "192.168.1.4")))
        m.refreshConnections()
        let vm = MonitorViewModel()
        vm.start(model: m)
        defer { vm.stop() }
        let slack = try #require(vm.groups.first { $0.app?.id == T.slack.id })
        let browser = try #require(vm.groups.first { $0.app?.id == T.browser.id })
        #expect(slack.network == "Multiple" && browser.network == "Local network")
        for order in [SortOrder.forward, .reverse] {
            vm.sortOrder = [KeyPathComparator(\MonitorRow.network, order: order)]
            vm.refresh()
            let names = try #require(vm.groups.first { $0.app?.id == T.slack.id }).servers.map(\.network)
            let expected: ComparisonResult = order == .forward ? .orderedAscending : .orderedDescending
            #expect(names.count == 2 && names[0].localizedStandardCompare(names[1]) == expected)
        }
    }

    @Test func networksUpdateMonthlyOnlyWithTheCityDatabase() throws {
        let m = Self.model()
        let build = try #require(m.networkDatabaseDate)
        let later = build.addingTimeInterval(62 * 86_400)
        m.updateSettings { $0.updateCityDatabaseMonthly = true }
        #expect(m.databaseUpdatesDue(now: later).isEmpty)
        m.geoDatabase = GeoIPLibrary.Info(databaseType: "DBIP-City-Lite", buildDate: build, isCityLevel: true,
                                          url: URL(fileURLWithPath: "/nonexistent"), isDownloaded: true)
        #expect(m.databaseUpdatesDue(now: later) == [.city, .asn])
        #expect(m.databaseUpdatesDue(now: build).isEmpty)
        // One file being current does not hold back the other.
        m.geoDatabase?.buildDate = later
        #expect(m.databaseUpdatesDue(now: later) == [.asn])
        m.updateSettings { $0.updateCityDatabaseMonthly = false }
        #expect(m.databaseUpdatesDue(now: later).isEmpty)
    }
}
