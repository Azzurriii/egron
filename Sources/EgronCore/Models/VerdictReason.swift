import Foundation

/// The reasons a verdict gives when no rule or blocklist decided it. The text is stored with the connection and printed
/// by the command line tool, so it stays English and never changes; the app shows its own translation.
public enum VerdictReason: String, Sendable, CaseIterable {
    case filterOff = "Filter is off, connection not evaluated"
    case monitoringOnly = "Monitoring only: this connection was not filtered"
    case systemDHCP = "Network address setup by macOS, always allowed"
    case dnsRelay = "DNS lookups relayed by Egron"
    case lockdownLoopback = "Lockdown allows loopback connections"
    case lockdown = "Blocked by Lockdown"
    case localNetworkAllowed = "No rule matched: incoming connections from the local network are allowed"
    case incomingAllowed = "No rule matched: incoming connections are allowed by default"
    case incomingDenied = "No rule matched: incoming connections are denied by default"
    case alertMode = "No rule matched: Alert Mode asks you"
    case silentAllow = "No rule matched: Silent Allow lets it through"
    case silentDeny = "No rule matched: Silent Deny blocks it"
    case earlierDecision = "No rule applies now, the earlier decision stands"
    case egronNotRunning = "No rule matched. Allowed because Egron was not running to ask"
    case egronNotRunningDenied = "No rule matched. Denied because Egron was not running to ask"
    case alertTimedOut = "Denied because the alert was not answered in time"
    case allowedByUser = "Allowed by you"
    case deniedByUser = "Denied by you"
    case alertsOffAllowed = "No rule matched. Allowed because alerts are switched off"
    case alertsOffDenied = "No rule matched. Denied because alerts are switched off"
    case tooManyAlertsAllowed = "No rule matched. Allowed because too many alerts were waiting"
    case tooManyAlertsDenied = "No rule matched. Denied because too many alerts were waiting"
}

extension Verdict {
    /// Starts the reason when a pinned path rule would have matched the earlier build of the program.
    public static let programChangedNote = "The program changed since its rule was made. "

    public init(action: RuleAction, source: Source, reason: VerdictReason, programChanged: Bool = false) {
        self.init(action: action, source: source, reason: (programChanged ? Self.programChangedNote : "") + reason.rawValue)
    }
}
