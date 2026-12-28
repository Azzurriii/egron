import Foundation
import EgronCore

// The words the app shows for EgronCore's values. EgronCore itself stays in English: the command line tool, exports and
// the filter extension use it, and they do not follow the app's language.

// MARK: - Rules

nonisolated extension RuleAction {
    var localizedTitle: String {
        switch self {
        case .allow: String(localized: "Allow")
        case .deny: String(localized: "Deny")
        case .ask: String(localized: "Ask")
        }
    }
}

nonisolated extension ServerMatcher {
    var localizedKindTitle: String {
        switch self {
        case .any: String(localized: "Any", comment: "Any server, port or protocol.")
        case .appleDomains: "Apple"
        case .host: String(localized: "Host")
        case .domain: String(localized: "Domain")
        case .cidr(let r): r.isSingleAddress ? "IP" : String(localized: "IP range")
        case .country: String(localized: "Country")
        }
    }

    /// "any server", "wss-primary.slack.com", "any server in slack.com", "10.0.0.0/8", "any server in France or Spain".
    var localizedPhrase: String {
        switch self {
        case .any: return String(localized: "any server", comment: "Used inside a sentence or a rule title: “Allow Safari → any server”.")
        case .host(let h): return h
        case .domain(let d): return Self.anyServer(inDomain: d)
        case .cidr(let r): return r.description
        case .country(let codes):
            if codes.count > 3 { return String(localized: "any server in \(codes.count) countries", comment: "Used inside a sentence or a rule title.") }
            let names = CountryNames.names(codes).formatted(.list(type: .or))
            return String(localized: "Server.InCountries", defaultValue: "any server in \(names)",
                          comment: "Used inside a sentence or a rule title. The value is one to three country names: “France or Spain”.")
        case .appleDomains: return String(localized: "Apple domains")
        }
    }

    static func anyServer(inDomain domain: String) -> String {
        String(localized: "any server in \(domain)", comment: "Used inside a sentence or a rule title. The value is a domain: “any server in slack.com”.")
    }
}

nonisolated extension PortMatcher {
    var localizedTitle: String { self == .any ? String(localized: "Any", comment: "Any server, port or protocol.") : title }
}

nonisolated extension TransportMatcher {
    var localizedTitle: String { self == .any ? String(localized: "Any", comment: "Any server, port or protocol.") : title }
}

nonisolated extension TrafficDirection {
    var localizedTitle: String { self == .outgoing ? String(localized: "Outgoing") : String(localized: "Incoming") }
}

nonisolated extension DirectionMatcher {
    var localizedTitle: String {
        switch self {
        case .outgoing: String(localized: "Outgoing")
        case .incoming: String(localized: "Incoming")
        case .both: String(localized: "Both", comment: "Both directions, outgoing and incoming.")
        }
    }
}

nonisolated extension NetworkInterface.Kind {
    private static let titles: [Self: String] = [
        .wifi: String(localized: "Wi-Fi"), .ethernet: String(localized: "Ethernet"), .vpn: String(localized: "VPN"),
        .loopback: String(localized: "Loopback"), .other: String(localized: "Other"),
    ]
    var localizedTitle: String { Self.titles[self] ?? rawValue }
}

nonisolated extension NetworkInterface {
    /// "Wi-Fi (en0)"
    var localizedName: String { kind == .other ? name : "\(kind.localizedTitle) (\(name))" }
}

nonisolated extension InterfaceMatcher {
    var localizedTitle: String {
        switch self {
        case .any: String(localized: "Any interface")
        case .kind(let k): k.localizedTitle
        case .named(let n): n
        }
    }
}

nonisolated extension RuleLifetime {
    var localizedTitle: String {
        switch self {
        case .forever: String(localized: "Forever")
        case .untilQuit: String(localized: "Until Quit")
        case .untilLogout: String(localized: "Until Logout")
        case .untilRestart: String(localized: "Until Restart")
        case .until(let d): String(localized: "Until \(d.formatted(date: .abbreviated, time: .shortened))", comment: "A rule’s lifetime. The value is a date and time.")
        }
    }
}

nonisolated extension AppleServices {
    static var localizedTitle: String { String(localized: "Apple services") }
}

nonisolated extension RuleAction {
    /// "Allow Slack → any server in slack.com"
    func localizedTitle(for who: String, server: String) -> String {
        switch self {
        case .allow: String(localized: "Allow \(who) → \(server)", comment: "A rule’s title: application, then server.")
        case .deny: String(localized: "Deny \(who) → \(server)", comment: "A rule’s title: application, then server.")
        case .ask: String(localized: "Ask \(who) → \(server)", comment: "A rule’s title, for a rule that asks each time: application, then server.")
        }
    }
}

nonisolated extension Rule {
    /// "Allow Slack → any server in slack.com"
    func localizedTitle(appGroups: [AppGroup]) -> String {
        let who: String = switch condition.app {
        case .any: String(localized: "all", comment: "All apps, in a rule title: “Allow all → any server”.")
        case .app(let a): a.name
        case .group(let id): (appGroups.first { $0.id == id }?.name).map(AppGroup.localizedMention) ?? String(localized: "Missing app group")
        case .appleServices: AppleServices.localizedTitle
        }
        return action.localizedTitle(for: who, server: condition.server.localizedPhrase)
    }

    func localizedName(appGroups: [AppGroup]) -> String { name.isEmpty ? localizedTitle(appGroups: appGroups) : name }
}

nonisolated extension AppGroup {
    static func localizedMention(_ name: String) -> String {
        String(localized: "\(name) (group)", comment: "The name of an application group, where application names are listed too.")
    }
}

nonisolated extension IdentifyBy {
    var localizedTitle: String { self == .signature ? String(localized: "Code signature") : String(localized: "Executable path") }
}

nonisolated extension RuleSuggestionKind {
    var localizedTag: String {
        switch self {
        case .redundant: String(localized: "Redundant")
        case .appMissing: String(localized: "App missing")
        case .unused: String(localized: "Unused 90 d", comment: "A tag on a rule that matched nothing for 90 days.")
        case .programChanged: String(localized: "Program changed")
        }
    }
}

nonisolated extension RuleIssue {
    var localizedText: String {
        switch self {
        case .invalidHost(let h): String(localized: "“\(h)” is not a valid host name.")
        case .invalidDomain(let d): String(localized: "“\(d)” is not a valid domain.")
        case .noCountry: String(localized: "Choose at least one country.")
        case .invalidCountry(let code): String(localized: "“\(code)” is not a country code.")
        case .reversedPorts(let lo, let hi): String(localized: "The port range \(String(lo)) to \(String(hi)) is reversed.")
        case .portZero: String(localized: "Port 0 is not valid.")
        case .noDays: String(localized: "Choose at least one day.")
        case .unknownDay: String(localized: "The schedule names a day that does not exist.")
        case .invalidTime: String(localized: "The schedule has a time outside the day.")
        }
    }
}

nonisolated extension RuleFact {
    func localizedText(appGroups: [AppGroup]) -> String {
        func title(_ rule: Rule) -> String { rule.localizedTitle(appGroups: appGroups) }
        switch self {
        case .ruleOff: return String(localized: "This rule is turned off, so connections fall through to the next rule or your mode.")
        case .groupOff(let name): return String(localized: "This rule’s group “\(name)” is turned off, so the rule does not apply.")
        case .appMissing: return String(localized: "The app with this code signature is no longer installed, so this rule can’t match anything.")
        case .priority(let overridden):
            let first = String(localized: "Priority rule: it decides before every rule that is not a priority rule, and before blocklists.")
            return overridden == 0 ? first : [first, String(localized: "It overrides \(overridden) rules with a different action.")].sentenceJoined
        case .priorityRuleDecidesFirst(let r): return String(localized: "The priority rule “\(title(r))” decides first where both match.")
        case .moreSpecific(let r): return String(localized: "More specific than “\(title(r))”, so it decides first.")
        case .alreadyDecided(let r): return String(localized: "Every connection this rule matches is already decided the same way by “\(title(r))”.")
        case .winsTie(let r): return String(localized: "Conflicts with “\(title(r))”. This rule wins because deny wins a tie.")
        case .losesTie(let r): return String(localized: "Conflicts with “\(title(r))”, which wins because deny wins a tie.")
        case .lastResort: return String(localized: "Applies when no more specific rule matches.")
        case .noOverlap: return String(localized: "No other rule decides the same connections.")
        case .scheduled: return String(localized: "Outside its scheduled times, connections fall through to the next rule or your mode.")
        }
    }
}

// MARK: - Modes and profiles

nonisolated extension OperatingMode {
    var localizedTitle: String {
        switch self {
        case .alert: String(localized: "Alert", comment: "The operating mode that asks about each new connection.")
        case .silentAllow: String(localized: "Silent Allow")
        case .silentDeny: String(localized: "Silent Deny")
        }
    }
    var localizedLongTitle: String { self == .alert ? String(localized: "Alert Mode") : localizedTitle }
    var localizedSummary: String {
        switch self {
        case .alert: String(localized: "Ask about connections no rule covers.")
        case .silentAllow: String(localized: "Allow and log connections no rule covers.")
        case .silentDeny: String(localized: "Deny and log connections no rule covers.")
        }
    }
}

nonisolated extension IncomingDefault {
    var localizedTitle: String { action.localizedTitle }
}

nonisolated extension Profile {
    /// When Egron switches to this profile, and its mode when it does not ask.
    var localizedSubtitle: String {
        var parts: [String] = []
        if isFallback { parts.append(String(localized: "Fallback for unknown networks")) }
        if autoSwitch, !wifiNetworks.isEmpty {
            let names = wifiNetworks.map { String(localized: "Quoted.Name", defaultValue: "“\($0)”", comment: "A name in quotation marks.") }.namesJoined
            parts.append(String(localized: "Wi-Fi \(names)", comment: "The value is one or more network names in quotation marks."))
        }
        if autoSwitch, activatesOnEthernet { parts.append(NetworkInterface.Kind.ethernet.localizedTitle) }
        if parts.isEmpty { parts.append(String(localized: "Manual only")) }
        if mode != .alert && !isFallback { parts.append(mode.localizedTitle) }
        return parts.commaJoined
    }
}

// MARK: - Alerts

nonisolated extension AlertDecision.Remember {
    var localizedTitle: String {
        switch self {
        case .once: String(localized: "Once", comment: "How long an answer to an alert lasts: for this connection only.")
        case .fiveMinutes, .fifteenMinutes, .thirtyMinutes, .oneHour, .oneDay, .oneWeek: TimeText.durationTitle(duration ?? 0)
        case .untilQuit: RuleLifetime.untilQuit.localizedTitle
        case .untilLogout: RuleLifetime.untilLogout.localizedTitle
        case .untilRestart: RuleLifetime.untilRestart.localizedTitle
        case .forever: RuleLifetime.forever.localizedTitle
        }
    }
}

nonisolated extension PendingAlert {
    var localizedDetailLine: String {
        var parts = [direction.localizedTitle,
                     String(localized: "\(endpoint.transport.title) port \(PortServices.display(endpoint.port))", comment: "A protocol and a port: “TCP port 443 (https)”.")]
        if let helper = app.helperName { parts.append(String(localized: "via \(helper)", comment: "The helper program that opened the connection for the app.")) }
        return parts.commaJoined
    }
}

nonisolated extension AlertDecision {
    func localizedSummary(for alert: PendingAlert) -> String {
        let server: String = switch serverScope {
        case .host: alert.endpoint.displayHost
        case .domain: alert.endpoint.host.map { ServerMatcher.anyServer(inDomain: DomainName.baseDomain(of: $0)) } ?? alert.endpoint.ip
        case .any: ServerMatcher.any.localizedPhrase
        }
        let port = portScope == .one ? String(localized: "on port \(String(alert.endpoint.port))", comment: "Inside a sentence: “Your choice applies to Safari → any server, on port 443, from now on.”")
            : String(localized: "on any port", comment: "Inside a sentence: “Your choice applies to Safari → any server, on any port, from now on.”")
        let duration = switch remember {
        case .once: String(localized: "for this connection only")
        case .untilQuit: RuleSentence.lifetime(.untilQuit, appName: alert.app.name)
        case .untilLogout: RuleSentence.lifetime(.untilLogout)
        case .untilRestart: RuleSentence.lifetime(.untilRestart)
        case .forever: RuleSentence.lifetime(.forever)
        case .fiveMinutes, .fifteenMinutes, .thirtyMinutes, .oneHour, .oneDay, .oneWeek: TimeText.durationPhrase(remember.duration ?? 0)
        }
        let (source, destination) = alert.direction == .incoming ? (server, alert.app.name) : (alert.app.name, server)
        return String(localized: "Your choice applies to \(source) → \(destination), \(port), \(duration).",
                      comment: "Who connects, to whom, port and how long: “Your choice applies to Safari → apple.com, on port 443, from now on.” For an incoming connection the server comes first.")
    }
}

nonisolated extension CodeSigning {
    var localizedSummary: String {
        switch kind {
        case .developerID: String(localized: "Developer ID: \(signerName ?? String(localized: "unknown developer")), verified")
        case .appleSystem: String(localized: "Apple system software, verified")
        case .adHoc: String(localized: "Ad-hoc signature (unsigned developer tool)")
        case .unsigned: String(localized: "Not signed")
        }
    }
}

// MARK: - Connections and places

nonisolated extension Connection {
    func localizedState(now: Date = Date()) -> String {
        switch state {
        case .established:
            guard let since = establishedAt else { return String(localized: "Established") }
            if case .now = TimeText.age(since, now) { return String(localized: "Established just now") }
            return String(localized: "Established for \(TimeText.since(since, to: now))", comment: "How long a connection has been open: “Established for 3 h”.")
        case .closed: return String(localized: "Closed", comment: "The state of a connection.")
        case .blocked: return String(localized: "Blocked before connect")
        case .datagram: return String(localized: "Datagram")
        }
    }
}

nonisolated extension GeoLocation {
    var localizedCountry: String { isLocal ? CommonText.localNetwork : (CountryNames.byCode[countryCode] ?? country) }

    /// "Paris, FR"
    var localizedShortName: String { hasCity ? "\(city), \(countryCode)" : localizedCountry }

    /// "Paris, France"
    var localizedLongName: String { hasCity ? "\(city), \(localizedCountry)" : localizedCountry }

    /// "Springfield, Illinois, United States": the most precise name, for detail views.
    var localizedPlaceName: String {
        guard !isLocal else { return CommonText.localNetwork }
        return [city, region ?? "", localizedCountry].filter { !$0.isEmpty }.reduce(into: [String]()) { out, part in
            if out.last != part { out.append(part) }
        }.joined(separator: ", ")
    }
}

nonisolated extension CountryStat {
    var localizedCountry: String { CountryNames.byCode[countryCode] ?? country }
}

nonisolated extension Endpoint {
    var localizedNetwork: String { network?.label ?? (geo?.isLocal == true ? CommonText.localNetwork : CommonText.unknown) }
}

nonisolated extension TrafficRange {
    /// For a segmented control: "5m", "24h".
    var localizedLabel: String {
        switch self {
        case .m5: String(localized: "5m", comment: "The last 5 minutes, in a segmented control. Keep it very short.")
        case .m15: String(localized: "15m", comment: "The last 15 minutes, in a segmented control. Keep it very short.")
        case .h1: String(localized: "1h", comment: "The last hour, in a segmented control. Keep it very short.")
        case .h24: String(localized: "24h", comment: "The last 24 hours, in a segmented control. Keep it very short.")
        case .d7: String(localized: "7d", comment: "The last 7 days, in a segmented control. Keep it very short.")
        case .d30: String(localized: "30d", comment: "The last 30 days, in a segmented control. Keep it very short.")
        case .m12: String(localized: "12m", comment: "The last 12 months, in a segmented control. Keep it very short.")
        }
    }

    var localizedTitle: String {
        switch self {
        case .m5: String(localized: "Last 5 minutes")
        case .m15: String(localized: "Last 15 minutes")
        case .h1: String(localized: "Last hour")
        case .h24: String(localized: "Last 24 hours")
        case .d7: String(localized: "Last 7 days")
        case .d30: String(localized: "Last 30 days")
        case .m12: String(localized: "Last 12 months")
        }
    }

    /// Ends a sentence: "No traffic from Safari in the last hour."
    var localizedPhrase: String {
        switch self {
        case .m5: String(localized: "in the last 5 minutes", comment: "Goes inside a sentence: “No traffic from Safari in the last 5 minutes.”")
        case .m15: String(localized: "in the last 15 minutes", comment: "Goes inside a sentence: “No traffic from Safari in the last 15 minutes.”")
        case .h1: String(localized: "in the last hour", comment: "Goes inside a sentence: “No traffic from Safari in the last hour.”")
        case .h24: String(localized: "in the last 24 hours", comment: "Goes inside a sentence: “No traffic from Safari in the last 24 hours.”")
        case .d7: String(localized: "in the last 7 days", comment: "Goes inside a sentence: “No traffic from Safari in the last 7 days.”")
        case .d30: String(localized: "in the last 30 days", comment: "Goes inside a sentence: “No traffic from Safari in the last 30 days.”")
        case .m12: String(localized: "in the last 12 months", comment: "Goes inside a sentence: “No traffic from Safari in the last 12 months.”")
        }
    }
}

nonisolated extension TrackerCategory {
    var localizedTitle: String {
        switch self {
        case .analytics: String(localized: "Analytics", comment: "A kind of tracker.")
        case .advertising: String(localized: "Advertising", comment: "A kind of tracker.")
        case .crashReporting: String(localized: "Crash reporting", comment: "A kind of tracker.")
        case .location: String(localized: "Tracker.Location", defaultValue: "Location", comment: "A kind of tracker: it follows where the user is.")
        case .messaging: String(localized: "Messaging", comment: "A kind of tracker.")
        }
    }
}

nonisolated extension MenuBarGraphShape {
    var localizedTitle: String {
        switch self {
        case .lines: String(localized: "Lines", comment: "The shape of the graph in the menu bar.")
        case .stream: String(localized: "Stream", comment: "The shape of the graph in the menu bar.")
        case .bars: String(localized: "Bars", comment: "The shape of the graph in the menu bar.")
        case .activityBars: String(localized: "Activity Bars", comment: "The shape of the graph in the menu bar.")
        case .trafficMeter: String(localized: "Traffic Meter", comment: "The shape of the graph in the menu bar.")
        }
    }
}

// MARK: - Blocklists

nonisolated extension BlocklistEntryKind {
    var localizedTitle: String {
        switch self {
        case .host: String(localized: "Host")
        case .domain: String(localized: "Domain + subdomains")
        case .ip: "IP"
        case .cidr: "CIDR"
        }
    }
}

nonisolated extension Blocklist {
    var localizedSource: String {
        switch source {
        case .ruleGroup: String(localized: "Rule group")
        case .imported: String(localized: "Imported file")
        case .builtIn: String(localized: "Built into Egron")
        case .remote(let url): url.host() ?? String(localized: "Subscription")
        }
    }

    /// Lists the app made say what they are in the app's language; the stored summary is English.
    var localizedSummary: String {
        switch source {
        case .builtIn: String(localized: "Analytics, advertising, crash reporting and location trackers known to the Exodus Privacy database, built into Egron and updated with it. Trackers that apps need to work (such as push notifications) are left out.")
        case .imported: String(localized: "A plain-text list you imported. Egron reads it as data only: one domain, address or range per line. Import the file again to refresh the list.")
        case .remote: String(localized: "A list you subscribed to. Egron downloads it again every week and keeps the last good copy if a download fails. It reads the list as data only: one domain, address or range per line.")
        case .ruleGroup: summary
        }
    }

    var localizedKinds: String {
        var names = false, addresses = false, ranges = false
        for entry in entries {
            switch entry.kind { case .host, .domain: names = true; case .ip: addresses = true; case .cidr: ranges = true }
            if names && addresses && ranges { break }
        }
        let kinds = [names ? String(localized: "Domains") : nil, addresses ? String(localized: "IPs", comment: "IP addresses, as a kind of blocklist entry.") : nil,
                     ranges ? "CIDR" : nil].compactMap { $0 }
        return kinds.isEmpty ? String(localized: "Empty") : kinds.namesJoined
    }
}

nonisolated extension BlocklistDownload.Offer {
    /// What the list blocks. The name and address are its maintainers' own.
    var localizedSummary: String {
        switch name {
        case "HaGeZi Light": String(localized: "Ads, tracking, metrics and phishing, with very little that sites need. About 80,000 domains.")
        case "HaGeZi Normal": String(localized: "All-round protection against ads, tracking, metrics, phishing and malware. About 180,000 domains.")
        case "HaGeZi Threat Intelligence Mini": String(localized: "Malware, phishing, scam and cryptojacking domains seen recently. About 170,000 domains.")
        case "OISD Small": String(localized: "Ads, tracking and malware, tuned to break nothing. About 60,000 domains.")
        case "OISD Big": String(localized: "The full OISD list of ads, tracking, malware and phishing. About 210,000 domains.")
        case "Steven Black Unified Hosts": String(localized: "Ads and malware hosts merged from several curated sources. About 80,000 hosts.")
        case "Peter Lowe’s Ad and Tracking Servers": String(localized: "A small, long-running list of ad and tracking servers. About 3,500 domains.")
        default: summary
        }
    }
}

// MARK: - Filter and DNS

nonisolated extension FilterStatus {
    /// What the traffic filter is really doing. Show it as it is: no other text may claim that the filter is active.
    var localizedText: String {
        switch self {
        case .active: String(localized: "Filter active")
        case .off: String(localized: "Filter off: not protecting")
        case .monitoringOnly: String(localized: "Monitoring only: not filtering")
        case .unavailable(SystemObserverBackend.restarting):
            String(localized: "Filter unavailable: \(String(localized: "The system network monitor stopped; restarting"))")
        case .unavailable(let reason): String(localized: "Filter unavailable: \(reason)")
        }
    }
}

nonisolated extension FilterSetupIssue {
    var localizedText: String {
        switch self {
        case .needsApproval: String(localized: "Waiting for Egron to be allowed in System Settings")
        case .filterNotAllowed: String(localized: "The content filter was not allowed")
        case .notInApplications: String(localized: "Egron has to run from the Applications folder")
        }
    }
}

nonisolated extension EncryptedDNSProvider {
    var localizedTitle: String {
        switch self {
        case .quad9: "Quad9"
        case .cloudflare: "Cloudflare"
        case .google: "Google Public DNS"
        case .nextDNS: "NextDNS"
        case .custom: String(localized: "Custom", comment: "A DNS server the user enters.")
        }
    }
}

nonisolated extension EncryptedDNSFallback {
    var localizedTitle: String {
        self == .failLookups ? String(localized: "Fail the lookup") : String(localized: "Use the network’s DNS")
    }
}

nonisolated extension EncryptedDNSError {
    var localizedText: String {
        switch self {
        case .invalidNextDNSProfile: String(localized: "Enter the ID of your NextDNS configuration")
        case .invalidURL: String(localized: "Enter the server’s https URL")
        case .invalidServerName: String(localized: "Enter the server’s name")
        case .invalidAddresses: String(localized: "Enter the server’s IP addresses")
        case .unsupportedTransport: String(localized: "This server doesn’t offer this protocol")
        }
    }
}

nonisolated extension EncryptedDNSStatus {
    /// Reasons come from the filter extension, which does not follow the app's language, and are shown as it words them.
    var localizedText: String {
        switch self {
        case .off: String(localized: "Off")
        case .starting: String(localized: "Waiting for the first lookup")
        case .encrypted: String(localized: "Encrypted")
        case .failing(let reason): String(localized: "Failing: \(reason)")
        case .usingNetworkDNS: String(localized: "Using the network’s DNS")
        case .unavailable(let reason): String(localized: "Unavailable: \(reason)")
        }
    }
}
