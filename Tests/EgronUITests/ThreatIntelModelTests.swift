import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor
@Suite("Threat intel across launches") struct ThreatIntelModelTests {
    @Test func aCachedAnswerFromTodayIsNotAskedForAgain() async throws {
        let store = try Store(location: .memory)
        let now = Date(timeIntervalSince1970: 20_000 * 86_400 + 3_600)
        var cache = ThreatIntelCache()
        cache.spend(.abuseipdb, apiKey: "k", now: now)
        cache.record(ThreatIntelVerdict(ip: "8.8.8.8", provider: .abuseipdb, status: .clean, score: 0, detail: "", checkedAt: now),
                     apiKey: "k", now: now)
        try await store.setSetting(StoreKey.threatIntelCache, String(decoding: JSONEncoder().encode(cache), as: UTF8.self))
        let m = AppModel(store: store)
        m.watchesNetwork = false; m.loginItem = NoLoginItem(); m.clock = { now }
        await m.start()
        m.updateSettings(by: .user) { $0.threatIntelProvider = .abuseipdb; $0.threatIntelAPIKey = "k" }
        #expect(m.threatVerdict(forIP: "8.8.8.8")?.status == .clean)
        m.refreshThreatVerdict(forIP: "8.8.8.8")
        #expect(m.threatIntelChecks.isEmpty && m.abuseIPDBChecksToday == 1)
        await m.stop()
    }
}
