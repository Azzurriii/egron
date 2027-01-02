import Testing
import Foundation
@testable import EgronCore

struct RuleImpactTests {
    private func flow(_ host: String, app: AppIdentity = Fx.slack) -> Connection {
        Connection(app: app, endpoint: Endpoint(host: host, ip: "203.0.113.24", port: 443, transport: .tcp),
                   firstSeen: Fx.t0, verdict: Verdict(action: .deny, source: .oneTimeDecision, reason: ""))
    }

    @Test func editChecksBothScopesAndUsesPolicyInsteadOfHistoricalAnswers() async throws {
        let old = Fx.rule(.deny, server: .host("a.example"))
        var draft = old
        draft.condition.server = .host("b.example")
        let engine = Fx.engine([old])
        let flows = [flow("unused.example"), flow("a.example"), flow("c.example"), flow("b.example")]
        let changes = try await engine.impact(of: draft, on: flows[1...])
        #expect(changes.map(\.id) == [1, 3])
        #expect(changes.map(\.before) == [.deny, .ask])
        #expect(changes.map(\.after) == [.ask, .deny])
        #expect(engine.configuration.rules == [old])
    }

    @Test func replayRespectsListsProfilesExpiryAndCountry() async throws {
        let flows = [flow("listed.example"), flow("other.example")]
        let engine = RuleEngine(groups: [Fx.group], blocklists: [Fx.blocklist(["listed.example"])], countryOf: { _ in "DE" })
        var draft = Fx.rule(.allow, server: .country(["DE"]))
        let rows = try await engine.impact(of: draft, on: flows[...])
        #expect(rows.map(\.id) == [1])
        draft.lifetime = .until(Fx.t0.addingTimeInterval(-1))
        #expect(try await engine.impact(of: draft, on: flows[...]).isEmpty)
        let disabled = Fx.engine([], profile: Profile(name: "Other"))
        #expect(try await disabled.impact(of: Fx.rule(.deny), on: flows[...]).isEmpty)
    }
}
