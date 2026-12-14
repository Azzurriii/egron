import Foundation
import Testing
@testable import EgronCore

/// Reads the bundled `Resources/Trackers/trackers.json`, the same file the app ships.
@Suite("Known trackers") struct TrackerListTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let catalog = (try? TrackerCatalog(url: root.appendingPathComponent("Resources/Trackers/trackers.json"))) ?? .empty
    static var list: Blocklist { catalog.makeList(enabled: true, updatedAt: Fx.t0, sortOrder: 0) }

    @Test func theBundledListParses() {
        let c = Self.catalog
        #expect(c.version >= 1 && c.trackers.count >= 50)
        let domains = c.trackers.flatMap { $0.domains + $0.offListDomains }
        #expect(Set(domains).count == domains.count, "a domain belongs to one tracker")
        #expect(c.trackers.allSatisfy { !$0.company.isEmpty && !$0.name.isEmpty && !($0.domains + $0.offListDomains).isEmpty })
        for d in domains { #expect(BlocklistEntry("*." + d)?.kind == .domain, "\(d)") }
        // Every domain of a tracker apps do not need is on the list, nothing else.
        let blockable = Set(c.trackers.filter { !$0.isNeeded }.flatMap(\.domains).map { "*." + $0 })
        #expect(Set(Self.list.entries.map(\.value)) == blockable)
    }

    @Test func signInUpdatePaymentAndAIServicesAreNeverOnIt() {
        let index = BlocklistIndex(lists: [Self.list])
        let essential = [
            // sign-in
            "accounts.google.com", "oauth2.googleapis.com", "securetoken.googleapis.com", "identitytoolkit.googleapis.com",
            "firebaseinstallations.googleapis.com", "appleid.apple.com", "idmsa.apple.com", "login.microsoftonline.com",
            "login.live.com", "graph.facebook.com", "www.facebook.com", "github.com", "auth0.com", "okta.com",
            // updates
            "swscan.apple.com", "mesu.apple.com", "updates.cdn-apple.com", "update.googleapis.com", "dl.google.com",
            "release-assets.githubusercontent.com", "objects.githubusercontent.com", "raw.githubusercontent.com",
            "download.mozilla.org", "aus5.mozilla.org", "api.polar.sh", "download.db-ip.com",
            // payment
            "api.stripe.com", "js.stripe.com", "www.paypal.com", "api.paddle.com", "checkout.paddle.com", "buy.itunes.apple.com",
            // AI services
            "api.openai.com", "api.anthropic.com", "claude.ai", "generativelanguage.googleapis.com", "api.mistral.ai",
            "copilot-proxy.githubusercontent.com", "api.githubcopilot.com",
            // everyday services that share a company with a tracker
            "www.google.com", "www.googleapis.com", "fonts.googleapis.com", "mail.google.com", "www.yahoo.com", "www.amazon.com",
            "s3.amazonaws.com", "mixpanel.com", "segment.com", "amplitude.com", "www.adobe.com", "unity.com", "slack.com",
            "push.apple.com", "api.push.apple.com",
            // tracker vendors' own dashboards and sign-in pages, which share a domain with their collectors
            "hq1.appsflyer.com", "suite.adjust.com", "dash.adjust.com", "max.applovin.com", "dash.applovin.com",
            "marketing.criteo.com", "backstage.taboola.com", "my.outbrain.com", "www.comscore.com",
            "platform.chartboost.com", "publisher.inmobi.com", "console.fyber.com", "publisher.vungle.com",
            "dashboard.tapjoy.com", "app.appodeal.com", "dashboard.appboy.com", "my.tealiumiq.com",
            "login.rubiconproject.com", "heapanalytics.com", "apps.pubmatic.com", "login.teads.tv", "console.teads.tv",
            // link redirects people click: sponsored search results, shared deep links
            "www.googleadservices.com", "adj.st", "go.link", "app.link",
        ]
        for host in essential {
            #expect(index.match(host: host, ip: nil) == nil, "\(host) must not be blocked")
        }
    }

    @Test func trackersMatchWithTheirCompany() throws {
        let c = Self.catalog
        let ga = try #require(c.match(host: "ssl.Google-Analytics.com"))
        #expect(ga.tracker.company == "Google" && ga.domain == "google-analytics.com" && ga.tracker.category == .analytics)
        #expect(c.match(host: "api.mixpanel.com")?.tracker.company == "Mixpanel")
        #expect(c.match(host: "mixpanel.com") == nil && c.match(host: "203.0.113.9") == nil && c.match(host: nil) == nil)
    }

    @Test func neededTrackersAreReportedButNotBlocked() throws {
        let c = Self.catalog
        let push = try #require(c.match(host: "api.onesignal.com"))
        #expect(push.tracker.isNeeded && push.tracker.company == "OneSignal")
    }

    /// Domains that also serve a vendor's own sign-in or site are reported under the vendor, never on the list.
    @Test func offListDomainsAreReportedButNotBlocked() throws {
        let c = Self.catalog
        let index = BlocklistIndex(lists: [Self.list])
        let appsFlyer = try #require(c.match(host: "launches.appsflyer.com"))
        #expect(appsFlyer.tracker.company == "AppsFlyer" && appsFlyer.domain == "appsflyer.com" && !appsFlyer.tracker.isListed("appsflyer.com"))
        #expect(index.match(host: "launches.appsflyer.com", ip: nil) == nil)
        // A vendor with both kinds: its collector hosts are listed, the rest of its domain is only reported.
        let collector = try #require(c.match(host: "api.vungle.com"))
        #expect(collector.domain == "api.vungle.com" && collector.tracker.isListed(collector.domain))
        let dashboard = try #require(c.match(host: "publisher.vungle.com"))
        #expect(dashboard.domain == "vungle.com" && !dashboard.tracker.isListed(dashboard.domain))
    }

    @Test func anOlderVersionsListStillDecodes() throws {
        // A list saved before built-in and subscribed lists existed has none of their fields.
        let json = #"{"id":"6B0C5E2A-6F3D-4E8B-9C1A-2B3C4D5E6F70","name":"x.txt","summary":"","source":{"imported":{"path":"/tmp/x.txt"}},"isEnabled":true,"entries":[],"blockedToday":0,"updatedAt":0,"sortOrder":0}"#
        let list = try JSONDecoder().decode(Blocklist.self, from: Data(json.utf8))
        #expect(list.checkedAt == nil && list.lastError == nil && list.skippedLines == nil && list.remoteURL == nil)
    }
}

@Suite("Blocklist formats and downloads") struct BlocklistFormatTests {
    @Test func onlyValidEntityTagsCanBeReplayedAndNoneFollowRedirects() throws {
        for tag in ["\"abc\"", "W/\"123\"", "\"\""] { #expect(BlocklistDownload.validETag(tag) == tag) }
        for tag in ["*", "abc", "\"", "\"a\", \"b\"", "\"a\r\nb\"", "\"" + String(repeating: "x", count: 512) + "\""] {
            #expect(BlocklistDownload.validETag(tag) == nil)
        }
        var request = URLRequest(url: URL(string: "https://example.com/list")!)
        request.setValue("\"private\"", forHTTPHeaderField: "If-None-Match")
        let redirected = try #require(BlocklistDownload.redirectedRequest(request))
        #expect(redirected.value(forHTTPHeaderField: "If-None-Match") == nil)
        request.url = URL(string: "http://example.com/list")
        #expect(BlocklistDownload.redirectedRequest(request) == nil)
    }

    @Test func canonicalAndGeneralParsingAgree() {
        let label = String(repeating: "a", count: 63)
        let valid = ["a.example", "a_b.example", "*.a-1.example", label + ".example"]
        for name in valid {
            let fast = BlocklistEntry(canonicalName: name[...])
            #expect(fast != nil && fast == BlocklistEntry(" " + name.uppercased() + ". "))
        }
        for name in ["*.local", "a..example", "a-.example", "*.a.-b", label + "a.example", "a/b", "a##b", "127.0.0.1"] {
            #expect(BlocklistEntry(canonicalName: name[...]) == nil)
        }
        let result = BlocklistParser.parse("a.example\r\n*.b.example\u{2028}A.Example.\n# ignored\rc.example")
        #expect(result.duplicates == 1 && result.rejectedLines == 0)
        #expect(result.hasSameEntries(as: Fx.blocklist(["*.b.example", "a.example", "c.example"]).entries))
        #expect(!result.hasSameEntries(as: Fx.blocklist(["*.b.example", "a.example", "b.example"]).entries))
    }

    @Test func readsEveryCommonFormat() {
        let text = """
        [Adblock Plus 2.0]
        ! Title: a list
        # comment
        plain.example
        *.wild.example
        0.0.0.0 hosts.example
        127.0.0.1 localhost
        ::1 localhost
        255.255.255.255 broadcasthost
        0.0.0.0 0.0.0.0
        ||adblock.example^
        ||options.example^$third-party
        @@||exception.example^
        ||path.example/ads^
        198.51.100.7
        203.0.113.0/24
        2001:db8::/32
        """
        let r = BlocklistParser.parse(text)
        #expect(r.entries.map(\.value) == ["plain.example", "*.wild.example", "hosts.example", "*.adblock.example",
                                           "198.51.100.7", "203.0.113.0/24", "2001:db8::/32"])
        #expect(r.entries.map(\.kind) == [.host, .domain, .host, .domain, .ip, .cidr, .cidr])
        #expect(r.rejectedLines == 3 && r.duplicates == 0)
    }

    /// `example.com##.ad` hides part of a page. Read as a comment after a domain, it would block the whole site.
    @Test func cosmeticRulesAreSkippedNotReadAsDomains() {
        let text = """
        reddit.example##.promoted
        video.example#@#.ad
        search.example#?#div:has(.x)
        shop.example#comment
          ! an indented comment
          # another
        kept.example # a comment after a space
        """
        let r = BlocklistParser.parse(text)
        #expect(r.entries.map(\.value) == ["kept.example"])
        #expect(r.rejectedLines == 4)
    }

    @Test func aHostsLineCanNameSeveralHosts() {
        let r = BlocklistParser.parse("0.0.0.0 a.example b.example\n127.0.0.1 localhost localhost.localdomain\n0.0.0.0 c.example not_a_host! a.example")
        #expect(r.entries.map(\.value) == ["a.example", "b.example", "c.example"])
        #expect(r.rejectedLines == 1 && r.duplicates == 1)
    }

    @Test func aListStopsAtTheEntryLimit() throws {
        let text = "a.example\nb.example\na.example\nc.example\n"
        let fits = BlocklistParser.parse(text, maxEntries: 3)
        #expect(!fits.isOverLimit && fits.entries.count == 3 && fits.duplicates == 1)
        let over = BlocklistParser.parse(text, maxEntries: 2)
        #expect(over.isOverLimit && over.entries.count == 2)
        #expect(throws: BlocklistDownload.Failure.tooManyEntries) { try BlocklistDownload.read(Data(text.utf8), maxEntries: 2) }
    }

    @Test func onlyHTTPSAddressesCanBeSubscribed() {
        #expect(BlocklistDownload.subscriptionURL("https://example.com/list.txt")?.absoluteString == "https://example.com/list.txt")
        #expect(BlocklistDownload.subscriptionURL("  small.oisd.nl/domainswild ")?.absoluteString == "https://small.oisd.nl/domainswild")
        for bad in ["http://example.com/list.txt", "ftp://example.com/x", "file:///etc/hosts", "https://", "", "https://user:pw@example.com/x",
                    "https://exa mple.com/x"] {
            #expect(BlocklistDownload.subscriptionURL(bad) == nil, "\(bad)")
        }
    }

    @Test func aPlainHTTPDownloadIsRefusedBeforeAnyRequest() async {
        await #expect(throws: BlocklistDownload.Failure.notHTTPS) {
            _ = try await BlocklistDownload.fetch(URL(string: "http://example.com/list.txt")!)
        }
    }

    @Test func aSubscriptionIsDueWeekly() {
        var list = Blocklist(name: "x", source: .remote(url: URL(string: "https://example.com/x")!))
        #expect(BlocklistDownload.isDue(list, now: Fx.t0))
        list.checkedAt = Fx.t0
        #expect(!BlocklistDownload.isDue(list, now: Fx.t0.addingTimeInterval(6 * 86_400)))
        #expect(BlocklistDownload.isDue(list, now: Fx.t0.addingTimeInterval(7 * 86_400)))
        #expect(BlocklistDownload.isDue(list, now: Fx.t0.addingTimeInterval(-60)), "a clock set back does not stop updates")
        #expect(!BlocklistDownload.isDue(Fx.blocklist(["a.example"]), now: Fx.t0))
        list.lastError = "offline"
        #expect(!BlocklistDownload.isDue(list, now: Fx.t0.addingTimeInterval(1800)))
        #expect(BlocklistDownload.isDue(list, now: Fx.t0.addingTimeInterval(3600)), "a failed download is tried again within the hour")
    }

    @Test func aDownloadStopsAtTheSizeLimit() throws {
        var body = BlocklistDownload.Body(limit: 10)
        try body.admit(expectedLength: -1)   // the server did not say
        try body.admit(expectedLength: 10)
        #expect(throws: BlocklistDownload.Failure.tooLarge) { try body.admit(expectedLength: 11) }
        try body.append(Data(repeating: 0x61, count: 6))
        try body.append(Data(repeating: 0x61, count: 4))
        #expect(throws: BlocklistDownload.Failure.tooLarge) { try body.append(Data([0x61])) }
        #expect(body.data.count == 10)
    }

    @Test func aDownloadedBodyMustBeTextWithEntries() throws {
        #expect(throws: BlocklistDownload.Failure.notText) { try BlocklistDownload.read(Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00])) }
        #expect(throws: BlocklistDownload.Failure.empty(rejectedLines: 1)) {
            try BlocklistDownload.read(Data("# only comments\n! and a rule we can't use\nexample.com/path\n".utf8))
        }
        let read = try BlocklistDownload.read(Data("0.0.0.0 ads.example\n||track.example^\n".utf8))
        #expect(read.entries.map(\.value) == ["ads.example", "*.track.example"])
    }

    /// Downloads every list offered in the Subscribe sheet through the real code. Needs the network, so it runs
    /// only when `EGRON_NETWORK_TESTS` is set.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EGRON_NETWORK_TESTS"] != nil, "Set EGRON_NETWORK_TESTS=1 to download the offered lists"),
          arguments: BlocklistDownload.offers)
    func everyOfferedListDownloadsAndParses(_ offer: BlocklistDownload.Offer) async throws {
        let result = try await BlocklistDownload.fetch(offer.url)
        #expect(result.entries.count > 1_000, "\(offer.name): \(result.entries.count) entries")
        #expect(result.rejectedLines < result.entries.count / 100, "\(offer.name): \(result.rejectedLines) lines skipped")
        print("\(offer.name): \(result.entries.count) entries, \(result.rejectedLines) lines skipped")
    }
}
