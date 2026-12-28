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
            .accessibilityLabel(action.localizedTitle)
            .help(action.localizedTitle)
    }
}

extension NetworkInterface.Kind {
    static let allKinds: [NetworkInterface.Kind] = [.wifi, .ethernet, .vpn, .loopback, .other]
}

extension DirectionMatcher {
    var symbolName: String {
        switch self {
        case .outgoing: "arrow.up.right"
        case .incoming: "arrow.down.left"
        case .both: "arrow.up.arrow.down"
        }
    }
    var accessibilityTitle: String { self == .both ? String(localized: "Both directions") : localizedTitle }
}

extension RuleSuggestionKind {
    var tone: TagLabel.Tone {
        switch self { case .redundant: .neutral; case .appMissing: .danger; case .unused: .warning; case .programChanged: .warning }
    }
}

enum RuleText {
    /// "1 hr, 5 min left" until `end`, rounded up to the minute.
    static func timeLeft(until end: Date, now: Date) -> String {
        let seconds = end.timeIntervalSince(now)
        guard seconds > 0 else { return String(localized: "Expired") }
        let minutes = (seconds / 60).rounded(.up)
        let text = Duration.seconds(minutes * 60).formatted(.units(allowed: [.weeks, .days, .hours, .minutes], width: .abbreviated,
                                                                      maximumUnitCount: 2))
        return String(localized: "\(text) left", comment: "Time left before a rule expires: “1 hr, 5 min left”.")
    }

    static func appName(_ matcher: AppMatcher, appGroups: [AppGroup]) -> String {
        switch matcher {
        case .any: String(localized: "Any app")
        case .app(let ref): ref.name
        case .group(let id): (appGroups.first { $0.id == id }?.name).map(AppGroup.localizedMention) ?? String(localized: "Missing app group")
        case .appleServices: String(localized: "Apple Services")
        }
    }

    /// "Weekdays, 9:00 to 17:00", "Sat, Sun, 22:00 to 6:00 the next day", "Every day, all day".
    static func schedule(_ s: RuleSchedule, calendar: Calendar = .current) -> String {
        [days(s.weekdays, calendar: calendar), hours(s, calendar: calendar)].commaJoined
    }

    static func days(_ weekdays: Set<Int>, calendar: Calendar = .current) -> String {
        switch weekdays {
        case Set(RuleSchedule.weekdayNumbers): String(localized: "Every day")
        case RuleSchedule.workdays: String(localized: "Weekdays")
        case RuleSchedule.weekend: String(localized: "Weekends")
        default: dayNames(weekdays, calendar: calendar)
        }
    }

    static func dayNames(_ weekdays: Set<Int>, calendar: Calendar = .current) -> String {
        orderedWeekdays(calendar: calendar).filter(weekdays.contains).map { calendar.shortWeekdaySymbols[$0 - 1] }.namesJoined
    }

    static func hours(_ s: RuleSchedule, calendar: Calendar = .current) -> String {
        let start = time(s.start, calendar: calendar), end = time(s.end, calendar: calendar)
        if s.start == s.end { return s.start == 0 ? String(localized: "all day") : String(localized: "24 hours from \(start)") }
        return s.end < s.start ? String(localized: "\(start) to \(end) the next day") : TimeSelection.span(start, end)
    }

    static func time(_ minutes: Int, calendar: Calendar = .current) -> String {
        RuleDraft.time(minutes: minutes, calendar: calendar).formatted(date: .omitted, time: .shortened)
    }

    /// 1 to 7 (Sunday is 1), starting on the first day of the week in the Mac's locale.
    static func orderedWeekdays(calendar: Calendar = .current) -> [Int] {
        (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
    }

    static func port(_ c: RuleCondition) -> String {
        c.transport == .any ? c.port.localizedTitle : "\(c.port.localizedTitle) \(c.transport.title)"
    }

    static func identity(_ matcher: AppMatcher, appGroups: [AppGroup]) -> String {
        switch matcher {
        case .any: return String(localized: "Applies to every application")
        case .group(let id):
            guard let g = appGroups.first(where: { $0.id == id }) else { return String(localized: "The application group no longer exists") }
            return String(localized: "\(g.members.count) apps in this group")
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
///
/// Each part is a phrase that takes the sentence so far, so every language can put it where it belongs.
enum RuleSentence {
    static func make(_ rule: Rule, appGroups: [AppGroup], lifetimePhrase: String? = nil) -> String {
        let c = rule.condition
        var appName: String?
        let subject: String
        switch c.app {
        case .any: subject = String(localized: "any app", comment: "The subject of a rule’s sentence: “Allow any app to connect to apple.com.”")
        case .app(let ref): subject = ref.name; appName = ref.name
        case .group(let id):
            subject = (appGroups.first { $0.id == id }?.name).map { String(localized: "apps in the “\($0)” group", comment: "The subject of a rule’s sentence.") }
                ?? String(localized: "an app group that no longer exists", comment: "The subject of a rule’s sentence.")
        case .appleServices: subject = String(localized: "macOS background services", comment: "The subject of a rule’s sentence.")
        }
        let server: String = switch c.server {
        case .any, .host, .domain, .country, .appleDomains: c.server.localizedPhrase
        case .cidr(let r): r.isSingleAddress ? r.description : String(localized: "any address in \(r.description)", comment: "The server in a rule’s sentence. The value is an address range such as 10.0.0.0/8.")
        }
        var s = main(rule.action, c.direction, subject, server)
        switch (c.port, c.transport) {
        case (.any, .any): break
        case (.any, let t): s = String(localized: "\(s) over \(t.title)", comment: "A rule’s sentence so far, then a protocol: “Allow Safari to connect to any server over UDP”.")
        case (.single(let p), .any): s = String(localized: "\(s) on port \(String(p))", comment: "A rule’s sentence so far, then a port.")
        case (.single(let p), let t): s = String(localized: "\(s) on port \(String(p)) (\(t.title))", comment: "A rule’s sentence so far, then a port and a protocol.")
        case (.range(let a, let b), .any): s = String(localized: "\(s) on ports \(String(a)) to \(String(b))", comment: "A rule’s sentence so far, then a range of ports.")
        case (.range(let a, let b), let t):
            s = String(localized: "\(s) on ports \(String(a)) to \(String(b)) (\(t.title))", comment: "A rule’s sentence so far, then a range of ports and a protocol.")
        }
        if c.interface != .any {
            s = String(localized: "\(s) via \(c.interface.localizedTitle)", comment: "A rule’s sentence so far, then a network interface: “Allow Safari to connect to any server via Wi-Fi”.")
        }
        if let schedule = rule.schedule {
            s = String(localized: "RuleSentence.Schedule", defaultValue: "\(s) \(phrase(schedule))", comment: "A rule’s sentence so far, then when it applies: “Allow Safari to connect to any server on weekdays from 9:00 to 17:00”.")
        }
        let end = lifetimePhrase ?? lifetime(rule.lifetime, appName: appName)
        return String(localized: "RuleSentence.Lifetime", defaultValue: "\(s), \(end).", comment: "A rule’s whole sentence, then how long the rule lasts: “Allow Safari to connect to any server, from now on.”")
    }

    private static func main(_ action: RuleAction, _ direction: DirectionMatcher, _ app: String, _ server: String) -> String {
        switch (action, direction) {
        case (.allow, .outgoing): String(localized: "Allow \(app) to connect to \(server)", comment: "A rule’s sentence: application, then server.")
        case (.allow, .incoming): String(localized: "Allow \(app) to accept connections from \(server)", comment: "A rule’s sentence: application, then server.")
        case (.allow, .both): String(localized: "Allow \(app) to exchange connections with \(server)", comment: "A rule’s sentence, for both directions: application, then server.")
        case (.deny, .outgoing): String(localized: "Deny \(app) to connect to \(server)", comment: "A rule’s sentence: application, then server.")
        case (.deny, .incoming): String(localized: "Deny \(app) to accept connections from \(server)", comment: "A rule’s sentence: application, then server.")
        case (.deny, .both): String(localized: "Deny \(app) to exchange connections with \(server)", comment: "A rule’s sentence, for both directions: application, then server.")
        case (.ask, .outgoing): String(localized: "Ask me when \(app) wants to connect to \(server)", comment: "A rule’s sentence: application, then server.")
        case (.ask, .incoming): String(localized: "Ask me when \(app) wants to accept connections from \(server)", comment: "A rule’s sentence: application, then server.")
        case (.ask, .both): String(localized: "Ask me when \(app) wants to exchange connections with \(server)", comment: "A rule’s sentence, for both directions: application, then server.")
        }
    }

    /// "on weekdays from 9:00 to 17:00", "every day all day".
    static func phrase(_ s: RuleSchedule) -> String {
        let days: String = switch s.weekdays {
        case Set(RuleSchedule.weekdayNumbers): String(localized: "every day", comment: "Inside a rule’s sentence, before the hours.")
        case RuleSchedule.workdays: String(localized: "on weekdays", comment: "Inside a rule’s sentence, before the hours.")
        case RuleSchedule.weekend: String(localized: "on weekends", comment: "Inside a rule’s sentence, before the hours.")
        default: String(localized: "RuleSentence.OnDays", defaultValue: "on \(RuleText.dayNames(s.weekdays))", comment: "Inside a rule’s sentence, before the hours. The value is short day names: “Mon, Tue”.")
        }
        let start = RuleText.time(s.start), end = RuleText.time(s.end)
        let hours: String
        if s.start == s.end {
            hours = s.start == 0 ? String(localized: "all day") : String(localized: "for 24 hours from \(start)", comment: "Inside a rule’s sentence. The value is a time.")
        } else if s.end < s.start {
            hours = String(localized: "from \(start) to \(end) the next day", comment: "Inside a rule’s sentence. The values are times.")
        } else {
            hours = String(localized: "from \(start) to \(end)", comment: "Inside a rule’s sentence. The values are times.")
        }
        return String(localized: "RuleSentence.DaysAndHours", defaultValue: "\(days) \(hours)", comment: "Days, then hours, inside a rule’s sentence: “on weekdays from 9:00 to 17:00”.")
    }

    nonisolated static func lifetime(_ lifetime: RuleLifetime, appName: String? = nil) -> String {
        switch lifetime {
        case .forever: String(localized: "from now on", comment: "Ends a rule’s sentence.")
        case .untilQuit:
            appName.map { String(localized: "until \($0) quits", comment: "Ends a rule’s sentence. The value is an application.") }
                ?? String(localized: "until the app quits", comment: "Ends a rule’s sentence.")
        case .untilLogout: String(localized: "until you log out", comment: "Ends a rule’s sentence.")
        case .untilRestart: String(localized: "until the next restart", comment: "Ends a rule’s sentence.")
        case .until(let d): String(localized: "until \(d.formatted(date: .abbreviated, time: .shortened))", comment: "Ends a rule’s sentence. The value is a date and time.")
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
            .help(lifetime.localizedTitle)
        } else {
            Text(lifetime.localizedTitle)
        }
    }
}
