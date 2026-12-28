import Foundation
import Testing
@testable import EgronCore

@Suite("Alert answer lifetimes") struct RememberLifetimeTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let alert = PendingAlert(app: Fx.slack, endpoint: Endpoint(host: "wss-primary.slack.com", ip: "203.0.113.24", port: 443, transport: .tcp))

    @Test func eachAnswerMakesItsLifetime() throws {
        let timed: [(AlertDecision.Remember, TimeInterval)] = [
            (.fiveMinutes, 300), (.fifteenMinutes, 900), (.thirtyMinutes, 1800), (.oneHour, 3600), (.oneDay, 86_400), (.oneWeek, 604_800),
        ]
        for (remember, seconds) in timed {
            let rule = try #require(AlertDecision(action: .allow, remember: remember).makeRule(for: alert, groupID: Fx.group.id, now: now))
            #expect(rule.lifetime == .until(now.addingTimeInterval(seconds)))
            #expect(!rule.lifetime.isExpired(at: now.addingTimeInterval(seconds - 1)))
            #expect(rule.lifetime.isExpired(at: now.addingTimeInterval(seconds)))
        }
        let untimed: [(AlertDecision.Remember, RuleLifetime)] = [
            (.untilQuit, .untilQuit), (.untilLogout, .untilLogout), (.untilRestart, .untilRestart), (.forever, .forever),
        ]
        for (remember, lifetime) in untimed {
            let rule = try #require(AlertDecision(action: .deny, remember: remember).makeRule(for: alert, groupID: Fx.group.id, now: now))
            #expect(rule.lifetime == lifetime)
            #expect(!rule.lifetime.isExpired(at: now.addingTimeInterval(10 * 365 * 86_400)))
        }
        #expect(AlertDecision(action: .allow, remember: .once).makeRule(for: alert, groupID: Fx.group.id, now: now) == nil)
    }

    @Test func expiredTimedRulesNoLongerDecide() throws {
        let rule = try #require(AlertDecision(action: .allow, remember: .fiveMinutes).makeRule(for: alert, groupID: Fx.group.id, now: now))
        #expect(Fx.engine([rule], mode: .silentDeny).evaluate(alert.request, now: now.addingTimeInterval(299)).action == .allow)
        #expect(Fx.engine([rule], mode: .silentDeny).evaluate(alert.request, now: now.addingTimeInterval(300)).action == .deny)
    }

    @Test func theMenuOffersEveryChoice() {
        #expect(Set(AlertDecision.Remember.menuGroups.flatMap { $0 }) == Set(AlertDecision.Remember.allCases))
    }

    @Test func untilLogoutRoundTrips() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(RuleLifetime.untilLogout)
        #expect(String(decoding: data, as: UTF8.self) == #"{"endsAtLogout":true,"kind":"untilRestart"}"#)
        #expect(try JSONDecoder().decode(RuleLifetime.self, from: data) == .untilLogout)
        #expect(try JSONDecoder().decode(RuleLifetime.self, from: encoder.encode(RuleLifetime.untilRestart)) == .untilRestart)
    }

    @Test func olderAndNewerSettingsDecode() throws {
        func remember(_ json: String) throws -> AlertDecision.Remember {
            try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8)).defaultAlertRemember
        }
        #expect(try remember(#"{"showAlerts":true}"#) == .forever)
        #expect(try remember(#"{"defaultAlertRemember":"untilQuit"}"#) == .untilQuit)
        #expect(try remember(#"{"defaultAlertRemember":"forever"}"#) == .forever)
        #expect(try remember(#"{"defaultAlertRemember":"once"}"#) == .once)
        #expect(try remember(#"{"defaultAlertRemember":"oneWeek"}"#) == .oneWeek)
        // A value from a later version falls back to the default instead of losing every other setting.
        let later = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"showAlerts":false,"defaultAlertRemember":"untilLunch"}"#.utf8))
        #expect(later.defaultAlertRemember == .forever && !later.showAlerts)
    }
}
