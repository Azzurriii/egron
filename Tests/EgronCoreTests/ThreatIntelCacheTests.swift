import Foundation
import Testing
@testable import EgronCore

@Suite("Threat intel quota") struct ThreatIntelCacheTests {
    /// The start of a UTC day.
    let t0 = Date(timeIntervalSince1970: 20_000 * 86_400)

    func verdict(_ status: ThreatIntelVerdict.Status = .clean, failure: ThreatIntelVerdict.Failure? = nil,
                 rate: ThreatIntelRateLimit? = nil) -> ThreatIntelVerdict {
        var v = ThreatIntelVerdict(ip: "8.8.8.8", provider: .abuseipdb, status: status, score: 0, detail: "",
                                   checkedAt: t0, failure: failure)
        v.rateLimit = rate
        return v
    }

    func canSend(_ cache: ThreatIntelCache, key: String = "k", limit: Int = 2, after seconds: TimeInterval = 1) -> Bool {
        cache.canSend(.abuseipdb, apiKey: key, dailyLimit: limit, now: t0.addingTimeInterval(seconds))
    }

    @Test func stopsAtTheDailyLimitUntilTheNextDay() {
        var cache = ThreatIntelCache()
        cache.spend(.abuseipdb, apiKey: "k", now: t0)
        #expect(canSend(cache))
        cache.spend(.abuseipdb, apiKey: "k", now: t0)
        #expect(!canSend(cache) && canSend(cache, after: 86_400) && canSend(cache, key: "other"))
    }

    @Test func theProvidersCountWins() {
        var cache = ThreatIntelCache()
        cache.record(verdict(rate: ThreatIntelRateLimit(limit: 1_000, remaining: 10)), apiKey: "k", now: t0)
        #expect(cache.used(.abuseipdb, apiKey: "k", now: t0) == 990)
    }

    @Test func aSpentQuotaBlocksUntilTheResetTheProviderNames() {
        var cache = ThreatIntelCache()
        let reset = t0.addingTimeInterval(90_000)
        cache.record(verdict(.error, failure: .rateLimited, rate: ThreatIntelRateLimit(reset: reset)), apiKey: "k", now: t0)
        #expect(!canSend(cache, after: 86_500) && canSend(cache, after: 90_001))
    }

    @Test func withoutHeadersARefusalLastsTheRestOfTheDay() {
        var cache = ThreatIntelCache()
        cache.record(verdict(.error, failure: .rateLimited), apiKey: "k", now: t0)
        #expect(!canSend(cache, after: 86_399) && canSend(cache, after: 86_400))
    }

    @Test func verdictsSurviveEncodingAndExpireAfterThirtyDays() throws {
        var cache = ThreatIntelCache()
        cache.record(verdict(), apiKey: "k", now: t0)
        let again = try JSONDecoder().decode(ThreatIntelCache.self, from: JSONEncoder().encode(cache))
        #expect(again == cache && again.verdicts["8.8.8.8"] != nil)
        cache.prune(now: t0.addingTimeInterval(31 * 86_400))
        #expect(cache.verdicts.isEmpty)
    }
}
