import Foundation
import EgronCore

extension AppModel {
    /// Why a connection was allowed or denied. A verdict stores its reason in English, so the words come from what
    /// decided it; a reason this version does not know is shown as stored.
    func reasonText(_ verdict: Verdict) -> String {
        switch verdict.source {
        case .rule(let id):
            // A rule can change while Lockdown keeps the recorded verdict in place.
            guard let rule = rule(id: id), rule.title(appGroups: appGroups) == verdict.reason else { return verdict.reason }
            return rule.localizedTitle(appGroups: appGroups)
        case .blocklist(let id, let entry):
            guard let list = blocklists.first(where: { $0.id == id }) else { return verdict.reason }
            return String(localized: "Blocked by blocklist “\(list.name)” (matches \(entry))", comment: "The second value is the entry of the list that matched, such as a domain.")
        case .paused: return String(localized: "Protection was paused, so every connection was allowed")
        case .modeDefault, .incomingDefault, .oneTimeDecision, .filterDisabled, .lockdown, .systemEssential, .localNetworkIncoming:
            let changed = verdict.reason.hasPrefix(Verdict.programChangedNote)
            let fixed = changed ? String(verdict.reason.dropFirst(Verdict.programChangedNote.count)) : verdict.reason
            guard let reason = VerdictReason(rawValue: fixed) else { return verdict.reason }
            return changed ? [String(localized: "The program changed since its rule was made."), reason.localizedText].sentenceJoined : reason.localizedText
        }
    }
}

nonisolated extension VerdictReason {
    var localizedText: String {
        switch self {
        case .filterOff: String(localized: "Filter is off, connection not evaluated")
        case .monitoringOnly: String(localized: "Monitoring only: this connection was not filtered")
        case .systemDHCP: String(localized: "Network address setup by macOS, always allowed")
        case .dnsRelay: String(localized: "DNS lookups relayed by Egron")
        case .lockdownLoopback: String(localized: "Lockdown allows loopback connections")
        case .lockdown: String(localized: "Blocked by Lockdown")
        case .localNetworkAllowed: String(localized: "No rule matched: incoming connections from the local network are allowed")
        case .incomingAllowed: String(localized: "No rule matched: incoming connections are allowed by default")
        case .incomingDenied: String(localized: "No rule matched: incoming connections are denied by default")
        case .alertMode: String(localized: "No rule matched: Alert Mode asks you")
        case .silentAllow: String(localized: "No rule matched: Silent Allow lets it through")
        case .silentDeny: String(localized: "No rule matched: Silent Deny blocks it")
        case .earlierDecision: String(localized: "No rule applies now, the earlier decision stands")
        case .egronNotRunning: String(localized: "No rule matched. Allowed because Egron was not running to ask")
        case .egronNotRunningDenied: String(localized: "No rule matched. Denied because Egron was not running to ask")
        case .alertTimedOut: String(localized: "Denied because the alert was not answered in time")
        case .allowedByUser: String(localized: "Allowed by you")
        case .deniedByUser: String(localized: "Denied by you")
        case .alertsOffAllowed: String(localized: "No rule matched. Allowed because alerts are switched off")
        case .alertsOffDenied: String(localized: "No rule matched. Denied because alerts are switched off")
        case .tooManyAlertsAllowed: String(localized: "No rule matched. Allowed because too many alerts were waiting")
        case .tooManyAlertsDenied: String(localized: "No rule matched. Denied because too many alerts were waiting")
        }
    }
}
