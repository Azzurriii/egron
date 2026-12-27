import SwiftUI
import EgronCore


extension RuleAction {
    var symbolName: String {
        switch self {
        case .allow: "checkmark.circle.fill"
        case .deny: "minus.circle.fill"
        case .ask: "questionmark.circle.fill"
        }
    }
    var tint: Color {
        switch self {
        case .allow: Theme.allowed
        case .deny: Theme.denied
        case .ask: Theme.attention
        }
    }
}

struct RuleActionIcon: View {
    let action: RuleAction
    var size: CGFloat = 15
    var body: some View {
        Image(systemName: action.symbolName)
            .font(.system(size: size))
            .foregroundStyle(action.tint)
            .accessibilityLabel(LocalizedStringKey(action.title))
            .help(LocalizedStringKey(action.title))
    }
}

extension NetworkInterface.Kind {
    static let allKinds: [NetworkInterface.Kind] = [.wifi, .ethernet, .vpn, .loopback, .other]
    var displayTitle: String {
        switch self {
        case .wifi: "Wi-Fi"
        case .ethernet: String(localized: "Ethernet")
        case .vpn: "VPN"
        case .loopback: String(localized: "Loopback")
        case .other: String(localized: "Other")
        }
    }
}

extension InterfaceMatcher {
    var displayTitle: String {
        switch self {
        case .any: String(localized: "Any interface")
        case .kind(let k): k.displayTitle
        case .named(let n): n
        }
    }
}

extension DirectionMatcher {
    var symbolName: String {
        switch self {
        case .outgoing: "arrow.up.right"
        case .incoming: "arrow.down.left"
        case .both: "arrow.up.arrow.down"
        }
    }
    var accessibilityTitle: String {
        switch self {
        case .outgoing: String(localized: "Outgoing")
        case .incoming: String(localized: "Incoming")
        case .both: String(localized: "Both directions")
        }
    }
}

extension RuleSuggestionKind {
    var tone: TagLabel.Tone {
        switch self { case .redundant: .neutral; case .appMissing: .danger; case .unused: .warning; case .programChanged: .warning }
    }
    var pluralSummary: String {
        switch self {
        case .redundant: String(localized: "redundant"); case .appMissing: String(localized: "for an app that is no longer installed"); case .unused: String(localized: "unused for 90 days")
        case .programChanged: String(localized: "for a program that changed since the rule was made")
        }
    }
}

enum RuleText {
    static func server(_ matcher: ServerMatcher) -> String {
        switch matcher {
        case .any: String(localized: "any server")
        case .domain(let domain): String(localized: "any server in \(domain)")
        case .appleDomains: String(localized: "Apple domains")
        case .country(let codes):
            codes.count > 3
                ? String(localized: "any server in \(codes.count) countries")
                : String(localized: "any server in \(countryNames(codes).formatted(.list(type: .or).locale(displayLocale)))")
        case .host, .cidr: matcher.phrase
        }
    }

    static func countryNames(_ codes: Set<String>) -> [String] {
        codes.map { displayLocale.localizedString(forRegionCode: $0) ?? CountryCode.name($0) }.sorted()
    }

    static func title(_ rule: Rule, appGroups: [AppGroup]) -> String {
        let who: String
        switch rule.condition.app {
        case .any: who = String(localized: "all")
        case .app(let ref): who = ref.name
        case .group(let id):
            let name = appGroups.first { $0.id == id }?.name ?? String(localized: "app group")
            who = String(localized: "\(name) (group)")
        case .appleServices: who = NSLocalizedString(AppleServices.title, comment: "Rule subject")
        }
        let action = NSLocalizedString(rule.action.title, comment: "Rule action")
        return "\(action) \(who) → \(server(rule.condition.server))"
    }

    static func lifetimeTitle(_ lifetime: RuleLifetime) -> String {
        if case .until(let date) = lifetime {
            return String(localized: "Until \(date.formatted(date: .abbreviated, time: .shortened))")
        }
        return NSLocalizedString(lifetime.title, comment: "Rule lifetime")
    }

    /// "1 hr, 5 min left" until `end`, rounded up to the minute.
    static func timeLeft(until end: Date, now: Date) -> String {
        let seconds = end.timeIntervalSince(now)
        guard seconds > 0 else { return String(localized: "Expired") }
        let minutes = (seconds / 60).rounded(.up)
        let text = Duration.seconds(minutes * 60).formatted(.units(allowed: [.weeks, .days, .hours, .minutes], width: .abbreviated,
                                                                      maximumUnitCount: 2))
        return String(localized: "\(text) left")
    }

    static func appName(_ matcher: AppMatcher, appGroups: [AppGroup]) -> String {
        switch matcher {
        case .any: String(localized: "Any app")
        case .app(let ref): ref.name
        case .group(let id): (appGroups.first { $0.id == id }?.name).map { String(localized: "\($0) (group)") } ?? String(localized: "Missing app group")
        case .appleServices: String(localized: "Apple Services")
        }
    }

    /// "Weekdays, 9:00 to 17:00", "Sat, Sun, 22:00 to 6:00 the next day", "Every day, all day".
    static func schedule(_ s: RuleSchedule, calendar: Calendar = .current) -> String {
        days(s.weekdays, calendar: calendar) + ", " + hours(s, calendar: calendar)
    }

    static func days(_ weekdays: Set<Int>, calendar: Calendar = .current) -> String {
        switch weekdays {
        case Set(RuleSchedule.weekdayNumbers): return String(localized: "Every day")
        case RuleSchedule.workdays: return String(localized: "Weekdays")
        case RuleSchedule.weekend: return String(localized: "Weekends")
        default:
            return orderedWeekdays(calendar: calendar).filter(weekdays.contains)
                .map { calendar.shortWeekdaySymbols[$0 - 1] }.joined(separator: ", ")
        }
    }

    static func hours(_ s: RuleSchedule, calendar: Calendar = .current) -> String {
        if s.start == s.end { return s.start == 0 ? String(localized: "all day") : String(localized: "24 hours from \(time(s.start, calendar: calendar))") }
        let range = String(localized: "\(time(s.start, calendar: calendar)) to \(time(s.end, calendar: calendar))")
        return s.end < s.start ? String(localized: "\(range) the next day") : range
    }

    static func time(_ minutes: Int, calendar: Calendar = .current) -> String {
        RuleDraft.time(minutes: minutes, calendar: calendar).formatted(date: .omitted, time: .shortened)
    }

    /// 1 to 7 (Sunday is 1), starting on the first day of the week in the Mac's locale.
    static func orderedWeekdays(calendar: Calendar = .current) -> [Int] {
        (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
    }

    static func port(_ c: RuleCondition) -> String {
        if c.port == .any { return c.transport == .any ? String(localized: "Any") : String(localized: "Any \(c.transport.title)") }
        return c.transport == .any ? c.port.title : "\(c.port.title) \(c.transport.title)"
    }

    static func identity(_ matcher: AppMatcher, appGroups: [AppGroup]) -> String {
        switch matcher {
        case .any: return String(localized: "Applies to every application")
        case .group(let id):
            guard let g = appGroups.first(where: { $0.id == id }) else { return String(localized: "The application group no longer exists") }
            return g.members.count == 1 ? String(localized: "1 app in this group") : String(localized: "\(g.members.count) apps in this group")
        case .appleServices:
            return String(localized: "Background services that are part of macOS, verified by Apple’s code signature. Apps you open, web content and command line tools are not included.")
        case .app(let ref):
            switch ref.identifyBy {
            case .signature: return ref.bundleID.map { String(localized: "Matched by code signature (\($0))") } ?? String(localized: "Matched by code signature")
            case .path: return ref.path.map { String(localized: "Matched by path (\($0))") } ?? String(localized: "Matched by path")
            }
        }
    }
}

/// The plain-language sentence for a rule: "Allow Slack to connect to any server in slack.com on port 443 (TCP), from now on."
enum RuleSentence {
    static func make(_ rule: Rule, appGroups: [AppGroup], lifetimePhrase: String? = nil) -> String {
        let c = rule.condition
        let subject: String
        switch c.app {
        case .any: subject = String(localized: "any app")
        case .app(let ref): subject = ref.name
        case .group(let id):
            subject = appGroups.first { $0.id == id }.map { String(localized: "apps in the “\($0.name)” group") }
                ?? String(localized: "an app group that no longer exists")
        case .appleServices: subject = String(localized: "macOS background services")
        }
        let verb: String
        switch c.direction {
        case .outgoing: verb = String(localized: "to connect to")
        case .incoming: verb = String(localized: "to accept connections from")
        case .both: verb = String(localized: "to exchange connections with")
        }
        let server: String
        if case .cidr(let range) = c.server, !range.isSingleAddress {
            server = String(localized: "any address in \(range.description)")
        } else {
            server = RuleText.server(c.server)
        }
        var s: String
        switch rule.action {
        case .allow: s = String(localized: "Allow \(subject) \(verb) \(server)")
        case .deny: s = String(localized: "Deny \(subject) \(verb) \(server)")
        case .ask: s = String(localized: "Ask me when \(subject) wants \(verb) \(server)")
        }
        switch (c.port, c.transport) {
        case (.any, .any): break
        case (.any, let t): s = String(localized: "\(s) over \(t.title)")
        case (.single(let p), .any): s = String(localized: "\(s) on port \(String(p))")
        case (.single(let p), let t): s = String(localized: "\(s) on port \(String(p)) (\(t.title))")
        case (.range(let a, let b), .any): s = String(localized: "\(s) on ports \(String(a)) to \(String(b))")
        case (.range(let a, let b), let t): s = String(localized: "\(s) on ports \(String(a)) to \(String(b)) (\(t.title))")
        }
        if c.interface != .any { s = String(localized: "\(s) via \(c.interface.displayTitle)") }
        if let schedule = rule.schedule { s = String(localized: "Rule.Schedule", defaultValue: "\(s) \(phrase(schedule))") }
        let end = lifetimePhrase ?? lifetime(rule.lifetime, app: c.app)
        return String(localized: "\(s), \(end).")
    }

    /// "on weekdays from 9:00 to 17:00", "every day all day".
    static func phrase(_ s: RuleSchedule) -> String {
        let days: String
        switch s.weekdays {
        case Set(RuleSchedule.weekdayNumbers): days = String(localized: "every day")
        case RuleSchedule.workdays: days = String(localized: "on weekdays")
        case RuleSchedule.weekend: days = String(localized: "on weekends")
        default: days = String(localized: "on \(RuleText.days(s.weekdays))")
        }
        let hours: String
        if s.start == s.end {
            hours = s.start == 0 ? String(localized: "all day") : String(localized: "for 24 hours from \(RuleText.time(s.start))")
        } else {
            let start = RuleText.time(s.start), end = RuleText.time(s.end)
            hours = s.end < s.start
                ? String(localized: "from \(start) to \(end) the next day")
                : String(localized: "from \(start) to \(end)")
        }
        return days + " " + hours
    }

    static func lifetime(_ l: RuleLifetime, app: AppMatcher) -> String {
        switch l {
        case .forever: return String(localized: "from now on")
        case .untilQuit:
            if case .app(let ref) = app { return String(localized: "until \(ref.name) quits") }
            return String(localized: "until the app quits")
        case .untilLogout: return String(localized: "until you log out")
        case .untilRestart: return String(localized: "until the next restart")
        case .until(let d): return String(localized: "until \(d.formatted(date: .abbreviated, time: .shortened))")
        }
    }
}

/// Whether a scheduled rule is in force now, updated every minute. A rule that is off, in a group that is off, or
/// expired is never in force, whatever its schedule.
struct ScheduleStatus: View {
    let rule: Rule
    let schedule: RuleSchedule
    let isInert: Bool

    var body: some View {
        TimelineView(.everyMinute) { context in
            if !isInert && !rule.lifetime.isExpired(at: context.date) && schedule.contains(context.date, in: .autoupdatingCurrent) {
                TagLabel("In Force", tone: .success)
            } else {
                TagLabel("Not in Force", tone: .neutral)
            }
        }
        .help(RuleText.schedule(schedule))
    }
}

/// A rule's lifetime; a time limit shows the time left, updated every minute.
struct LifetimeText: View {
    let lifetime: RuleLifetime

    var body: some View {
        if case .until(let end) = lifetime {
            TimelineView(.everyMinute) { context in
                Text(RuleText.timeLeft(until: end, now: context.date))
            }
            .help(RuleText.lifetimeTitle(lifetime))
        } else {
            Text(RuleText.lifetimeTitle(lifetime))
        }
    }
}
