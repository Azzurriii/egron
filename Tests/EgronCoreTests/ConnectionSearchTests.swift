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

    @Test func matchesEveryStructuredField() {
        let c = connection()

        #expect(matches("app:slack", c))
        #expect(matches("app:com.tinyspeck", c))
        #expect(matches("host:example.com", c))
        #expect(matches("host:chat.example.com", c))
        #expect(matches("host:chat.example.c", c))
        #expect(!matches("host:example.com", connection(host: "notexample.com")))
        #expect(matches("ip:203.0.113.24", c))
        #expect(matches("ip:203.0.113.0/24", c))
        #expect(!matches("ip:198.51.100.0/24", c))
        #expect(matches("port:443", c))
        #expect(matches("port:https", c))
        #expect(matches("proto:tcp", c))
        #expect(matches("proto:TCP", c))
        #expect(matches("country:DE", c))
        #expect(matches("country:germany", c))
        #expect(matches("city:frankfurt", c))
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

    @Test func emptySearchMatchesEverything() {
        let query = ConnectionQuery.parse("  \n\t")
        #expect(query.isEmpty)
        #expect(query.matches(connection()))
    }
}
