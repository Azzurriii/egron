import Foundation
import os
import Testing
@testable import EgronCore

private typealias F = Fx

@Suite("Country rules") struct CountryRuleTests {
    /// 203.0.113.0/24, the address range of `Fx.req`, placed in one country.
    static func placing(_ code: String?) -> CountryLookup {
        let range = CIDR("203.0.113.0/24")!
        return { range.contains($0) ? code : nil }
    }

    static func engine(_ rules: [Rule], blocklists: [Blocklist] = [], countryOf: CountryLookup? = placing("DE")) -> RuleEngine {
        RuleEngine(rules: rules, groups: [F.group], blocklists: blocklists, mode: .alert, countryOf: countryOf)
    }

    static func database() throws -> CountryDatabase { try CountryDatabase(url: GeoIPTests.countryDB) }

    // MARK: - Matching

    @Test func matchesByAddressInBothDirections() {
        let rule = F.rule(.deny, server: .country(["DE", "FR"]), direction: .both)
        let engine = Self.engine([rule])
        #expect(engine.evaluate(F.req()).matchedRuleID == rule.id)
        #expect(engine.evaluate(F.req(host: nil)).matchedRuleID == rule.id)
        #expect(engine.evaluate(F.req(direction: .incoming)).matchedRuleID == rule.id)
        #expect(engine.evaluate(F.req(ip: "198.51.100.1")).matchedRuleID == nil)
        #expect(engine.evaluate(F.req(ip: nil)).matchedRuleID == nil)
        #expect(engine.applicableRules(for: F.req(), now: F.t0).map(\.id) == [rule.id])
    }

    @Test func matchesNothingWithoutADatabase() {
        #expect(Self.engine([F.rule(.deny, server: .country(["DE"]))], countryOf: nil).evaluate(F.req()).action == .ask)
    }

    @Test func anAddressThatMovedFollowsTheNewDatabase() {
        let rule = F.rule(.deny, server: .country(["DE"]))
        let config = Self.engine([rule]).configuration
        let before = RuleEngine(config, countryOf: Self.placing("DE"))
        #expect(before.evaluate(F.req()).action == .deny)
        // Reusing the earlier engine's blocklist index must not carry its lookup along.
        #expect(RuleEngine(config, reusing: before, countryOf: Self.placing("FR")).evaluate(F.req()).action == .ask)
    }

    @Test func everyEvaluatorUsesTheLookup() {
        let rule = F.rule(.deny, server: .country(["DE"]))
        let fallback = F.rule(.allow, server: .country(["DE", "FR"]))
        let engine = Self.engine([rule, fallback])
        #expect(CachedRuleEvaluator(countryOf: Self.placing("DE")).evaluate(F.req(), configuration: engine.configuration, now: F.t0).action == .deny)
        #expect(RuleEngineEvaluator(countryOf: Self.placing("DE")).evaluate(F.req(), configuration: engine.configuration, now: F.t0).action == .deny)
        #expect(engine.explain(F.req(), now: F.t0).next?.matchedRuleID == fallback.id)
        // Taking a blocklist entry away rebuilds the engine, which must keep the lookup.
        let listed = Self.engine([rule], blocklists: [F.blocklist(["*.slack.com"])]).explain(F.req(), now: F.t0)
        #expect(listed.verdict.matchedBlocklistID != nil && listed.next?.matchedRuleID == rule.id)
    }

    @Test func looksTheAddressUpOncePerDecision() {
        let lookups = OSAllocatedUnfairLock(initialState: 0)
        let counting: CountryLookup = { _ in lookups.withLock { $0 += 1 }; return "DE" }
        func count(_ rules: [Rule]) -> Int {
            let engine = Self.engine(rules, countryOf: counting)
            lookups.withLock { $0 = 0 }
            _ = engine.evaluate(F.req())
            return lookups.withLock { $0 }
        }
        let country = F.rule(.deny, server: .country(["DE", "FR"]))
        #expect(count([country, F.rule(.allow, server: .country(["DE"])), F.rule(.ask, server: .country(["DE", "IT"]))]) == 1)
        var off = country
        off.isEnabled = false
        #expect(count([off, F.rule(.deny, server: .domain("slack.com"))]) == 0)
    }

    // MARK: - Database

    @Test func theDatabaseKnowsPublicAddresses() throws {
        let db = try Self.database()
        #expect(db.country(of: IPAddress("8.8.8.8")!) == "US")
        #expect(db.country(of: IPAddress("::ffff:8.8.8.8")!) == "US")
    }

    @Test(arguments: ["8.8.8.8", "1.1.1.1", "77.88.8.8", "193.0.6.139", "202.12.27.33"])
    func aNAT64AddressIsPlacedByItsIPv4Address(_ ip: String) throws {
        let db = try Self.database()
        let country = try #require(db.country(of: IPAddress(ip)!))
        #expect(db.country(of: IPAddress("64:ff9b::\(ip)")!) == country)
        let engine = Self.engine([F.rule(.deny, server: .country([country]))], countryOf: db.country)
        #expect(engine.evaluate(F.req(ip: "64:ff9b::\(ip)")).action == .deny)
    }

    @Test(arguments: ["10.0.0.1", "192.168.1.4", "172.16.0.1", "127.0.0.1", "169.254.1.1", "100.64.0.1", "224.0.0.251", "255.255.255.255",
                      "::1", "fe80::1", "fd00::1", "ff02::fb", "192.0.2.1", "203.0.113.24", "240.0.0.1", "2001:db8::1",
                      "64:ff9b::10.0.0.1", "64:ff9b::127.0.0.1", "64:ff9b::203.0.113.24", "64:ff9b:1::808:808", "64:ff9b::1:808:808"])
    func localAndUnlistedAddressesNeverMatch(_ ip: String) throws {
        let db = try Self.database()
        #expect(db.country(of: IPAddress(ip)!) == nil)
        let engine = Self.engine([F.rule(.deny, server: .country(Set(CountryCode.all)))], countryOf: db.country)
        #expect(engine.evaluate(F.req(ip: ip)).action == .ask)
    }

    @Test func otherFilesAreRefused() throws {
        let dir = try GeoIPTests.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("x.mmdb")
        #expect(throws: (any Error).self) { try CountryDatabase(url: file) }
        try Data().write(to: file)
        #expect(throws: CountryDatabase.Failure.size(0)) { try CountryDatabase(url: file) }
        try Data("not a database".utf8).write(to: file)
        #expect(throws: MMDBError.metadataNotFound) { try CountryDatabase(url: file) }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(CountryDatabase.maxBytes + 1))
        try handle.close()
        #expect(throws: CountryDatabase.Failure.size(CountryDatabase.maxBytes + 1)) { try CountryDatabase(url: file) }
    }

    @Test func codes() {
        #expect(CountryCode.normalize("de") == "DE")
        for bad in ["", "D", "DEU", "ZZ", "??", "LAN", "D1", "ÄÖ", "ß"] { #expect(CountryCode.normalize(bad) == nil, "\(bad)") }
        // "XK" (Kosovo) is not an official ISO code, but the database uses it.
        #expect(Set(["DE", "US", "TW", "XK"]).isSubset(of: CountryCode.all))
        #expect(Set(["EU", "UN", "EZ", "ZZ"]).isDisjoint(with: CountryCode.all))
        #expect(CountryCode.name("DE") == "Germany")
    }

    // MARK: - Storage

    @Test func codingRoundTrip() throws {
        let server = ServerMatcher.country(["FR", "DE"])
        let data = try JSONEncoder().encode(server)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["kind"] as? String == "country" && object["countries"] as? [String] == ["DE", "FR"])
        #expect(try JSONDecoder().decode(ServerMatcher.self, from: data) == server)
        #expect(try JSONDecoder().decode(ServerMatcher.self, from: Data(#"{"kind":"country","countries":["de"]}"#.utf8)) == .country(["DE"]))
    }

    @Test(arguments: [#"{"kind":"country"}"#, #"{"kind":"country","countries":[]}"#, #"{"kind":"country","countries":["DE","ZZ"]}"#,
                      #"{"kind":"country","countries":["Germany"]}"#])
    func malformedCountriesAreRejected(_ json: String) {
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(ServerMatcher.self, from: Data(json.utf8)) }
    }

    @Test func archiveRoundTrip() throws {
        let rule = F.rule(.deny, server: .country(["DE", "FR"]))
        let data = try RulesArchive.export(groups: [F.group], rules: [rule], appGroups: [])
        #expect(try RulesArchive.decode(data).rules.first?.condition == rule.condition)
        let bad = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"FR\"", with: "\"Q1\"").utf8)
        #expect(throws: RulesArchive.ImportError.self) { try RulesArchive.decode(bad) }
        #expect(!RuleValidator.validate(F.rule(.deny, server: .country([]))).isEmpty)
        #expect(!RuleValidator.validate(F.rule(.deny, server: .country(["de"]))).isEmpty)
    }

    @Test func littleSnitchExportLeavesCountryRulesOut() throws {
        let export = try LittleSnitchExport(rules: [F.rule(.deny, server: .country(["DE"]))], groups: [F.group])
        #expect(export.count == 0 && export.skipped.count == 1)
    }

    // MARK: - Text and Tidy Up

    @Test func phrases() {
        #expect(ServerMatcher.country(["DE"]).phrase == "any server in Germany")
        #expect(ServerMatcher.country(["ES", "FR"]).phrase == "any server in France or Spain")
        #expect(ServerMatcher.country(["ES", "FR", "DE", "IT"]).phrase == "any server in 4 countries")
    }

    @Test func onlyASupersetOfCountriesCovers() {
        let one = F.rule(.deny, server: .country(["DE"])), two = F.rule(.deny, server: .country(["DE", "FR"]))
        let other = F.rule(.deny, server: .country(["IT"])), range = F.rule(.deny, server: .cidr(CIDR("203.0.113.0/24")!))
        #expect(RuleAnalyzer.redundantRuleIDs(in: [one, two, other, range], now: F.t0) == [one.id])
        #expect(RuleAnalyzer.redundantRuleIDs(in: [one, F.rule(.deny)], now: F.t0) == [one.id])
    }
}
