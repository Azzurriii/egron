import Foundation
import Testing
import EgronCore
@testable import EgronUI

/// The English wording. Tests run without the app's string catalog, so counts always use the plural form here.
@MainActor @Suite("Localized text") struct LocalizedTextTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let alert = PendingAlert(app: T.slack, endpoint: Endpoint(host: "wss.chat.example", ip: "203.0.113.24", port: 443, transport: .tcp))

    private func rule(_ action: RuleAction, _ server: ServerMatcher, group: RuleGroup) -> Rule {
        Rule(action: action, condition: RuleCondition(server: server), groupID: group.id)
    }

    @Test func elapsedTime() {
        #expect(TimeText.since(now.addingTimeInterval(-5), to: now) == "now" && TimeText.ago(now.addingTimeInterval(-5), to: now) == "just now")
        #expect(TimeText.since(now.addingTimeInterval(-120), to: now) == "2 min" && TimeText.ago(now.addingTimeInterval(-120), to: now) == "2 min ago")
        #expect(TimeText.since(now.addingTimeInterval(-7300), to: now) == "2 h")
        #expect(TimeText.since(now.addingTimeInterval(-94 * 86_400), to: now) == "94 d")
        #expect(TimeText.since(nil, to: now) == "Never")
    }

    @Test func durations() {
        #expect(AlertDecision.Remember.fiveMinutes.localizedTitle == "For 5 Minutes" && AlertDecision.Remember.untilLogout.localizedTitle == "Until Logout")
        #expect(TimeText.durationTitle(2 * 3600) == "For 2 Hours" && TimeText.durationTitle(3 * 86_400) == "For 3 Days")
        #expect(TimeText.durationTitle(14 * 86_400) == "For 2 Weeks" && TimeText.durationPhrase(1800) == "for 30 minutes")
    }

    @Test func alertSentences() {
        #expect(alert.localizedDetailLine == "Outgoing, TCP port 443 (https)")
        #expect(AlertDecision.quick(.allow).localizedSummary(for: alert)
                == "Your choice applies to Slack → any server in chat.example, on port 443, from now on.")
        #expect(AlertDecision(action: .allow, remember: .thirtyMinutes).localizedSummary(for: alert).hasSuffix("on port 443, for 30 minutes."))
        #expect(AlertDecision(action: .allow, remember: .untilLogout).localizedSummary(for: alert).hasSuffix("until you log out."))
    }

    @Test func incomingAlertNamesTheServerFirst() {
        var incoming = alert
        incoming.direction = .incoming
        #expect(AlertDecision(action: .allow, serverScope: .host, portScope: .any, remember: .once).localizedSummary(for: incoming)
                == "Your choice applies to wss.chat.example → Slack, on any port, for this connection only.")
    }

    /// The app's English and the English in problem reports say the same.
    @Test func filterStatus() {
        for status in [FilterStatus.active, .off, .monitoringOnly, .unavailable(reason: "extension missing")] {
            #expect(status.localizedText == status.text)
        }
        #expect(FilterStatus.active.localizedText == "Filter active" && FilterStatus.monitoringOnly.localizedText.contains("not filtering"))
    }

    @Test func ruleFacts() {
        let group = RuleGroup(name: "My Rules")
        let allow = rule(.allow, .domain("chat.example"), group: group), deny = rule(.deny, .domain("chat.example"), group: group)
        let facts = RuleAnalyzer.facts(about: deny, in: [allow, deny], groups: [group])
        #expect(facts.contains { $0.localizedText(appGroups: []).contains("deny wins a tie") })
    }

    @Test func unknownNetworksAndPlaces() {
        #expect(Endpoint(host: nil, ip: "8.8.8.8", port: 443, transport: .tcp).localizedNetwork == "Unknown")
        #expect(Endpoint(host: nil, ip: "10.0.0.1", port: 80, transport: .tcp, geo: .local).localizedNetwork == "Local network")
    }

    /// Verdicts are stored in English. The app finds the reason again from the stored words, so none may be missed.
    @Test func storedReasonsAreRecognized() {
        let m = AppModel.preview
        for reason in VerdictReason.allCases {
            #expect(reason.localizedText == reason.rawValue)
            let verdict = Verdict(action: .deny, source: .modeDefault(.alert), reason: reason, programChanged: true)
            #expect(m.reasonText(verdict) == Verdict.programChangedNote + reason.rawValue)
        }
        #expect(m.reasonText(Verdict(action: .deny, source: .modeDefault(.alert), reason: "from a later version")) == "from a later version")
        #expect(m.reasonText(Verdict(action: .deny, source: .rule(UUID()), reason: "Deny Slack → any server")) == "Deny Slack → any server")
    }

    @Test func ruleReasonPreservesTheRecordedDecision() {
        let model = AppModel.preview
        var deny = rule(.deny, .host("chat.example"), group: RuleGroup(name: "My Rules"))
        let verdict = Verdict(action: .deny, source: .rule(deny.id), reason: deny.title())
        deny.name = "Chat"
        model.rules = [deny]
        #expect(model.reasonText(verdict) == "Deny all → chat.example")
        model.rules[0].action = .allow
        #expect(model.reasonText(verdict) == verdict.reason)
        model.rules[0].action = .deny
        model.rules[0].condition.server = .any
        #expect(model.reasonText(verdict) == verdict.reason)
    }

    @Test func searchUsesDisplayedNetworkNames() {
        let context = AppModel.preview.searchContext(for: .parse(""))
        #expect(context.countryNames[GeoLocation.local.countryCode] == GeoLocation.local.localizedCountry)
        #expect(context.interfaceNames[.wifi] == NetworkInterface.Kind.wifi.localizedTitle)
    }

    @Test func aRenamedBlocklistIsNamedAsItIsNow() throws {
        let m = AppModel.preview
        let list = Blocklist(name: "Ads", source: .imported(path: "/tmp/ads.txt"))
        m.blocklists = [list]
        let verdict = Verdict(action: .deny, source: .blocklist(id: list.id, entry: "ads.example"), reason: "Blocked by blocklist “Old”")
        #expect(m.reasonText(verdict) == "Blocked by blocklist “Ads” (matches ads.example)")
    }
}
