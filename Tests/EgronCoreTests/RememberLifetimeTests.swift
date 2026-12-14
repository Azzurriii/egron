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

    @Test func titlesAndSummaries() {
        #expect(AlertDecision.Remember.fiveMinutes.title == "For 5 Minutes")
        #expect(AlertDecision.Remember.oneHour.title == "For 1 Hour")
        #expect(AlertDecision.Remember.oneDay.title == "For 1 Day")
        #expect(AlertDecision.Remember.oneWeek.title == "For 1 Week")
        #expect(AlertDecision.Remember.untilLogout.title == "Until Logout")
        #expect(AlertDecision(action: .allow, remember: .thirtyMinutes).summary(for: alert).hasSuffix("on port 443, for 30 minutes."))
        #expect(AlertDecision(action: .allow, remember: .untilLogout).summary(for: alert).hasSuffix("until you log out."))
        #expect(Set(AlertDecision.Remember.menuGroups.flatMap { $0 }) == Set(AlertDecision.Remember.allCases))
        #expect(RuleLifetime.presetDurations.map(RuleLifetime.durationTitle)
                == ["5 Minutes", "15 Minutes", "30 Minutes", "1 Hour", "1 Day", "1 Week"])
        for remember in AlertDecision.Remember.allCases {
            #expect(!remember.title.contains { "\u{2014}\u{2013}\u{00B7}\u{2022}".contains($0) })
        }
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
