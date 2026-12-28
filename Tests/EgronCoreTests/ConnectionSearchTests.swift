import Foundation
import Testing
@testable import EgronCore

@Suite("Connection search") struct ConnectionSearchTests {
    private let app = AppIdentity(name: "Slack", bundleID: "com.tinyspeck.slack", path: "/Applications/Slack.app", signing: .adHoc)

    private func connection(
        host: String? = "wss.chat.example.com",
        ip: String = "203.0.113.24",
        port: UInt16 = 443,
        transport: TransportProtocol = .tcp,
        country: String = "Germany",
        countryCode: String = "DE",
        city: String = "Frankfurt am Main",
        direction: TrafficDirection = .outgoing,
        action: RuleAction = .allow
    ) -> Connection {
        let geo = GeoLocation(city: city, country: country, countryCode: countryCode, latitude: 50.1, longitude: 8.7)
        let endpoint = Endpoint(host: host, ip: ip, port: port, transport: transport, geo: geo)
        let verdict = Verdict(action: action, source: .oneTimeDecision, reason: "test")
        return Connection(app: app, endpoint: endpoint, direction: direction, verdict: verdict)
    }

    private func matches(_ query: String, _ connection: Connection, showLocations: Bool = true) -> Bool {
        ConnectionQuery.parse(query).matches(connection, in: .init(showLocations: showLocations))
    }

    @Test func parsesQuotesNegationAndUnknownFieldsAsText() {
        let query = ConnectionQuery.parse("app:\"Google Chrome\" -host:ads.example \"new york\" -zzz mystery:value dir:in")

        #expect(query.terms.count == 6)
        #expect(query.terms[0].field == .app && query.terms[0].value == "Google Chrome" && !query.terms[0].isNegated)
        #expect(query.terms[1].field == .host && query.terms[1].value == "ads.example" && query.terms[1].isNegated)
        #expect(query.terms[2].field == nil && query.terms[2].value == "new york" && !query.terms[2].isNegated)
        #expect(query.terms[3].field == nil && query.terms[3].value == "zzz" && query.terms[3].isNegated)
        #expect(query.terms[4].field == nil && query.terms[4].value == "mystery:value" && !query.terms[4].isNegated)
        #expect(query.terms[5].field == .dir && query.terms[5].value == "in")

        let singleQuoted = ConnectionQuery.parse("city:'New York'")
        #expect(singleQuoted.terms[0].field == .city && singleQuoted.terms[0].value == "New York")

        let quotedUnknown = ConnectionQuery.parse("\"mystery:value\"")
        #expect(quotedUnknown.terms[0].field == nil && quotedUnknown.terms[0].value == "mystery:value")

        let spacedFieldValue = ConnectionQuery.parse("app: \"Google Chrome\"")
        #expect(spacedFieldValue.terms.count == 1 && spacedFieldValue.terms[0].value == "Google Chrome")

        let apostrophe = ConnectionQuery.parse("app:McDonald's")
        #expect(apostrophe.terms[0].value == "McDonald's")
    }

    @Test func countriesMatchTheNameTheAppShows() {
        let context = ConnectionQuery.Context(countryNames: ["DE": "德国", "SE": "瑞典"])
        for query in ["country:德国", "德国", "country:germany"] {
            #expect(ConnectionQuery.parse(query).matches(connection(), in: context), "\(query)")
        }
        #expect(!ConnectionQuery.parse("country:瑞典").matches(connection(), in: context))
    }

    @Test func localizedNetworkSearchRespectsVisibility() {
        var c = connection()
        c.endpoint.geo = .local
        var context = ConnectionQuery.Context(searchesInterface: true, countryNames: ["LAN": "Mạng cục bộ"])
        context.interfaceNames = [.wifi: "WLAN"]
        for query in ["WLAN", "\"WLAN (en0)\"", "Wi-Fi", "en0", "Mạng cục bộ", "country:\"Mạng cục bộ\""] {
            #expect(ConnectionQuery.parse(query).matches(c, in: context), "\(query)")
        }
        context.searchesInterface = false
        context.showLocations = false
        #expect(!ConnectionQuery.parse("WLAN").matches(c, in: context))
        #expect(!ConnectionQuery.parse("Mạng cục bộ").matches(c, in: context))
    }

    @Test func matchesEveryStructuredField() {
        let c = connection()

        #expect(matches("app:slack", c))
        #expect(matches("app:com.tinyspeck", c))
        #expect(matches("host:example.com", c))
        #expect(matches("host:chat.example.com", c))
        #expect(matches("host:chat.example.c", c))
        #expect(matches("host:EXAMPLE.COM.", c))
        #expect(matches("host:co", c))
        #expect(!matches("host:chat.example", c))
        #expect(!matches("host:example.com", connection(host: "notexample.com")))
        #expect(!matches("host:example.com", connection(host: "example.com.evil.net")))
        #expect(!matches("host:example.com", connection(host: "example.company.io")))
        #expect(matches("-host:example.com", connection(host: "example.com.evil.net")))
        #expect(matches("ip:203.0.113.24", c))
        #expect(matches("ip:203.0.113.0/24", c))
        #expect(!matches("ip:198.51.100.0/24", c))
        #expect(matches("port:443", c))
        #expect(matches("port:https", c))
        #expect(matches("proto:tcp", c))
        #expect(matches("proto:TCP", c))
        #expect(matches("country:DE", c))
        #expect(matches("country:germany", c))
        #expect(matches("country:ger", c))
        #expect(matches("city:frankfurt", c))
        let sweden = connection(country: "Sweden", countryCode: "SE", city: "Stockholm")
        #expect(!matches("country:DE", sweden) && !matches("country:den", sweden) && matches("-country:DE", sweden))
        let us = connection(country: "United States", countryCode: "US", city: "Ashburn")
        #expect(matches("country:US", us) && matches("country:states", us) && matches("country:\"united states\"", us))
        #expect(!matches("country:US", connection(country: "Russia", countryCode: "RU", city: "Moscow")))
        #expect(matches("verdict:allow", c))
        #expect(matches("dir:out", c))
        #expect(matches("dir:outgoing", c))
        #expect(!matches("dir:in", c))

        let incoming = connection(ip: "198.51.100.7", port: 53, transport: .udp,
                                  country: "Ireland", countryCode: "IE", city: "Dublin",
                                  direction: .incoming, action: .deny)
        #expect(matches("ip:198.51.100.0/24 port:53 proto:udp", incoming))
        #expect(matches("country:ie city:dublin verdict:deny dir:in", incoming))
        #expect(!matches("verdict:allow", incoming))

        var asked = c
        asked.verdict = Verdict(action: .ask, source: .modeDefault(.alert), reason: "test")
        #expect(matches("verdict:ask", asked))
    }

    @Test func combinesTermsWithANDAndNegation() {
        let c = connection()

        #expect(matches("app:slack host:example.com -port:80", c))
        #expect(matches("slack frankfurt -verdict:deny", c))
        #expect(!matches("app:slack port:53", c))
        #expect(!matches("app:other", c))
        #expect(!matches("-app:slack", c))
        #expect(matches("-app:safari", c))
        #expect(!matches("app:slack -country:DE", c))
        #expect(matches("app:slack -country:IE", c))
    }

    @Test func quotesGroupPhrasesAndUnknownFieldsRemainSearchableText() {
        let c = connection()

        #expect(matches("\"Frankfurt am Main\"", c))
        #expect(matches("city:\"Frankfurt am Main\"", c))
        #expect(matches("'Frankfurt am Main'", c))
        #expect(!matches("mystery:value", c))
        #expect(matches("-mystery:value", c))

        let ipv6 = connection(host: nil, ip: "2001:db8::1")
        #expect(matches("2001:db8::1", ipv6))
        #expect(matches("-2001:db8::2", ipv6))
    }

    @Test func bareWordsKeepOriginalFieldsAndSubstringBehavior() {
        let c = connection()

        #expect(matches("frankfurt", c))
        #expect(matches("https", c))
        #expect(matches("203.0.113", c))
        #expect(matches("wss.chat", c))
        #expect(!matches("berlin", c))
    }

    @Test func locationOperatorsRespectShowLocations() {
        let c = connection()

        #expect(!matches("country:DE", c, showLocations: false))
        #expect(!matches("city:Frankfurt", c, showLocations: false))
        #expect(!matches("frankfurt", c, showLocations: false))
        #expect(matches("app:slack", c, showLocations: false))
    }

    @Test func ruleAndListMatchTheNameThatDecided() {
        let ruleID = UUID(), listID = UUID()
        let context = ConnectionQuery.Context(ruleNames: [ruleID: "Block Chat Uploads"], listNames: [listID: "Known Trackers"])
        var byRule = connection(action: .deny)
        byRule.verdict = Verdict(action: .deny, source: .rule(ruleID), reason: "test")
        var byList = connection(action: .deny)
        byList.verdict = Verdict(action: .deny, source: .blocklist(id: listID, entry: "example.com"), reason: "test")

        #expect(ConnectionQuery.parse("rule:\"chat uploads\"").matches(byRule, in: context))
        #expect(!ConnectionQuery.parse("rule:chat").matches(byList, in: context))
        #expect(ConnectionQuery.parse("list:trackers").matches(byList, in: context))
        #expect(!ConnectionQuery.parse("list:trackers").matches(byRule, in: context))
        #expect(ConnectionQuery.parse("-list:trackers").matches(byRule, in: context))
        #expect(!ConnectionQuery.parse("rule:chat").matches(byRule, in: ConnectionQuery.Context()))
        #expect(ConnectionQuery.parse("rule:x").needsNames && !ConnectionQuery.parse("app:x").needsNames)
        #expect(!matches("verdict:ask", connection()) && !matches("verdict:ask", connection(action: .deny)))
    }

    @Test func splitsFinishedFieldTermsIntoTokens() {
        let a = ConnectionQuery.split("app:Slack country:\"United States\" chat ")
        #expect(a.tokens.map(\.text) == ["app:Slack", "country:\"United States\""])
        #expect(a.rest == "chat ")

        // The term still being typed, an open quote and unknown fields stay text.
        #expect(ConnectionQuery.split("app:Sla").tokens.isEmpty && ConnectionQuery.split("app:Sla").rest == "app:Sla")
        #expect(ConnectionQuery.split("city:\"New Yo ").tokens.isEmpty)
        #expect(ConnectionQuery.split("mystery:value ").tokens.isEmpty && ConnectionQuery.split("mystery:value ").rest == "mystery:value ")
        #expect(ConnectionQuery.split("app: ").rest == "app: ")
        #expect(ConnectionQuery.split("app: \"Google Chrome\" ").tokens.map(\.value) == ["Google Chrome"])
        #expect(ConnectionQuery.split("-verdict:deny x").tokens.map(\.text) == ["-verdict:deny"])

        // Joining gives text that splits back to the same tokens and parses to the same query.
        let tokens = [ConnectionQuery.Term(field: .app, value: "Google \"Chrome\""), ConnectionQuery.Term(field: .ip, value: "2001:db8::1", isNegated: true)]
        for rest in ["", "frank", "frank "] {
            let joined = ConnectionQuery.join(tokens: tokens, rest: rest)
            let back = ConnectionQuery.split(joined)
            #expect(back.tokens == tokens && back.rest == rest)
            #expect(ConnectionQuery.parse(joined).terms == tokens + (rest.isEmpty ? [] : [ConnectionQuery.Term(field: nil, value: "frank")]))
        }
        #expect(ConnectionQuery.join(tokens: [], rest: "slack") == "slack")
    }

    @Test func completesFieldNamesThenValues() {
        let values: (ConnectionQuery.Field) -> [String] = { field in
            switch field {
            case .country: ["Germany", "United States", "germany", "Ireland"]
            case .app: ["Google Chrome", "Slack"]
            default: []
            }
        }
        #expect(ConnectionQuery.completions(for: "slack co", values: values).map(\.text) == ["slack country:"])
        #expect(ConnectionQuery.completions(for: "c", values: values).map(\.label) == ["country:", "city:"])
        #expect(ConnectionQuery.completions(for: "-ve", values: values).map(\.text) == ["-verdict:"])
        let limited = ConnectionQuery.completions(for: "host:a", limit: 2) { _ in
            ["beta", "alpha", "ALPHA", "gamma", "apple", "another"]
        }
        #expect(limited.map(\.label) == ["host:alpha", "host:apple"])
        let countries = ConnectionQuery.completions(for: "slack country:", values: values)
        #expect(countries.map(\.label) == ["country:Germany", "country:\"United States\"", "country:Ireland"])
        #expect(countries[0].text == "slack country:Germany ")
        // Prefix matches come before matches inside the value.
        #expect(ConnectionQuery.completions(for: "country:land", values: values).map(\.label) == ["country:Ireland"])
        #expect(ConnectionQuery.completions(for: "country:e", values: values).map(\.label) == ["country:Germany", "country:\"United States\"", "country:Ireland"])
        #expect(ConnectionQuery.completions(for: "app:\"Goo", values: values).map(\.text) == ["app:\"Google Chrome\" "])
        #expect(ConnectionQuery.completions(for: "slack ", values: values).isEmpty)
        #expect(ConnectionQuery.completions(for: "zzz", values: values).isEmpty)
        #expect(ConnectionQuery.completions(for: "", values: values).isEmpty)
    }

    @Test func activityOverlapsATimeSpan() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var c = connection()
        c.firstSeen = start
        c.lastSeen = start.addingTimeInterval(60)
        #expect(c.wasActive(in: start.addingTimeInterval(30) ... start.addingTimeInterval(300)))
        #expect(c.wasActive(in: start.addingTimeInterval(-300) ... start))
        #expect(c.wasActive(in: start.addingTimeInterval(10) ... start.addingTimeInterval(20)))
        #expect(!c.wasActive(in: start.addingTimeInterval(61) ... start.addingTimeInterval(300)))
        #expect(!c.wasActive(in: start.addingTimeInterval(-300) ... start.addingTimeInterval(-1)))

        // Seen at the start and again eight hours later: folded, so nothing is known in between.
        var folded = connection()
        folded.connectionCount = 2
        folded.firstSeen = start
        folded.establishedAt = start.addingTimeInterval(28_800)
        folded.lastSeen = start.addingTimeInterval(28_860)
        #expect(!folded.wasActive(in: start.addingTimeInterval(10_800) ... start.addingTimeInterval(11_100)))
        #expect(folded.wasActive(in: start.addingTimeInterval(-60) ... start.addingTimeInterval(60)))
        #expect(folded.wasActive(in: start.addingTimeInterval(28_820) ... start.addingTimeInterval(28_900)))
        #expect(folded.wasActive(in: start.addingTimeInterval(28_700) ... start.addingTimeInterval(28_830)))

        // A blocked attempt at the end does not stretch an earlier opening across the gap.
        folded.state = .blocked
        folded.establishedAt = start.addingTimeInterval(60)
        #expect(!folded.wasActive(in: start.addingTimeInterval(10_800) ... start.addingTimeInterval(11_100)))
        #expect(folded.wasActive(in: start.addingTimeInterval(28_800) ... start.addingTimeInterval(28_900)))
    }

    @Test func emptySearchMatchesEverything() {
        let query = ConnectionQuery.parse("  \n\t")
        #expect(query.isEmpty)
        #expect(query.matches(connection()))
    }
}
