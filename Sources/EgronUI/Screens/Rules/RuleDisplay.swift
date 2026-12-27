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
            .accessibilityLabel(action.title)
            .help(action.title)
    }
}

extension NetworkInterface.Kind {
    static let allKinds: [NetworkInterface.Kind] = [.wifi, .ethernet, .vpn, .loopback, .other]
    var displayTitle: String {
        switch self {
        case .wifi: "Wi-Fi"
        case .ethernet: "Ethernet"
        case .vpn: "VPN"
        case .loopback: "Loopback"
        case .other: "Other"
        }
    }
}

extension InterfaceMatcher {
    var displayTitle: String {
        switch self {
        case .any: "Any interface"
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
        case .outgoing: "Outgoing"
        case .incoming: "Incoming"
        case .both: "Both directions"
        }
    }
}

extension RuleSuggestionKind {
    var tone: TagLabel.Tone {
        switch self { case .redundant: .neutral; case .appMissing: .danger; case .unused: .warning; case .programChanged: .warning }
    }
    var pluralSummary: String {
        switch self {
        case .redundant: "redundant"; case .appMissing: "for an app that is no longer installed"; case .unused: "unused for 90 days"
        case .programChanged: "for a program that changed since the rule was made"
        }
    }
}

enum RuleText {
    /// "1 hr, 5 min left" until `end`, rounded up to the minute.
    static func timeLeft(until end: Date, now: Date) -> String {
        let seconds = end.timeIntervalSince(now)
        guard seconds > 0 else { return "Expired" }
        let minutes = (seconds / 60).rounded(.up)
        let text = Duration.seconds(minutes * 60).formatted(.units(allowed: [.weeks, .days, .hours, .minutes], width: .abbreviated,
                                                                      maximumUnitCount: 2))
        return text + " left"
    }

    static func appName(_ matcher: AppMatcher, appGroups: [AppGroup]) -> String {
        switch matcher {
        case .any: "Any app"
        case .app(let ref): ref.name
        case .group(let id): (appGroups.first { $0.id == id }?.name).map { "\($0) (group)" } ?? "Missing app group"
        case .appleServices: "Apple Services"
        }
    }

    /// "Weekdays, 9:00 to 17:00", "Sat, Sun, 22:00 to 6:00 the next day", "Every day, all day".
    static func schedule(_ s: RuleSchedule, calendar: Calendar = .current) -> String {
        days(s.weekdays, calendar: calendar) + ", " + hours(s, calendar: calendar)
    }

    static func days(_ weekdays: Set<Int>, calendar: Calendar = .current) -> String {
        switch weekdays {
        case Set(RuleSchedule.weekdayNumbers): return "Every day"
        case RuleSchedule.workdays: return "Weekdays"
        case RuleSchedule.weekend: return "Weekends"
        default:
            return orderedWeekdays(calendar: calendar).filter(weekdays.contains)
                .map { calendar.shortWeekdaySymbols[$0 - 1] }.joined(separator: ", ")
        }
    }

    static func hours(_ s: RuleSchedule, calendar: Calendar = .current) -> String {
        if s.start == s.end { return s.start == 0 ? "all day" : "24 hours from \(time(s.start, calendar: calendar))" }
        let range = "\(time(s.start, calendar: calendar)) to \(time(s.end, calendar: calendar))"
        return s.end < s.start ? range + " the next day" : range
    }

    static func time(_ minutes: Int, calendar: Calendar = .current) -> String {
        RuleDraft.time(minutes: minutes, calendar: calendar).formatted(date: .omitted, time: .shortened)
    }

    /// 1 to 7 (Sunday is 1), starting on the first day of the week in the Mac's locale.
    static func orderedWeekdays(calendar: Calendar = .current) -> [Int] {
        (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
    }

    static func port(_ c: RuleCondition) -> String {
        c.transport == .any ? c.port.title : "\(c.port.title) \(c.transport.title)"
    }

    static func identity(_ matcher: AppMatcher, appGroups: [AppGroup]) -> String {
        switch matcher {
        case .any: return "Applies to every application"
        case .group(let id):
            guard let g = appGroups.first(where: { $0.id == id }) else { return "The application group no longer exists" }
            return "\(g.members.count) \(g.members.count == 1 ? "app" : "apps") in this group"
        case .appleServices:
            return "Background services that are part of macOS, verified by Apple’s code signature. Apps you open, web content and command line tools are not included."
        case .app(let ref):
            switch ref.identifyBy {
            case .signature: return ref.bundleID.map { "Matched by code signature (\($0))" } ?? "Matched by code signature"
            case .path: return ref.path.map { "Matched by path (\($0))" } ?? "Matched by path"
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
        case .any: subject = "any app"
        case .app(let ref): subject = ref.name
        case .group(let id): subject = (appGroups.first { $0.id == id }?.name).map { "apps in the “\($0)” group" } ?? "an app group that no longer exists"
        case .appleServices: subject = "macOS background services"
        }
        let verb: String
        switch c.direction {
        case .outgoing: verb = "to connect to"
        case .incoming: verb = "to accept connections from"
        case .both: verb = "to exchange connections with"
        }
        let server: String
        switch c.server {
        case .any, .host, .domain, .country, .appleDomains: server = c.server.phrase
        case .cidr(let r): server = r.isSingleAddress ? r.description : "any address in \(r.description)"
        }
        var s: String
        switch rule.action {
        case .allow: s = "Allow \(subject) \(verb) \(server)"
        case .deny: s = "Deny \(subject) \(verb) \(server)"
        case .ask: s = "Ask me when \(subject) wants \(verb) \(server)"
        }
        switch (c.port, c.transport) {
        case (.any, .any): break
        case (.any, let t): s += " over \(t.title)"
        case (.single(let p), .any): s += " on port \(p)"
        case (.single(let p), let t): s += " on port \(p) (\(t.title))"
        case (.range(let a, let b), .any): s += " on ports \(a) to \(b)"
        case (.range(let a, let b), let t): s += " on ports \(a) to \(b) (\(t.title))"
        }
        if c.interface != .any { s += " via \(c.interface.displayTitle)" }
        if let schedule = rule.schedule { s += " " + phrase(schedule) }
        return s + ", " + (lifetimePhrase ?? lifetime(rule.lifetime, app: c.app)) + "."
    }

    /// "on weekdays from 9:00 to 17:00", "every day all day".
    static func phrase(_ s: RuleSchedule) -> String {
        let days: String
        switch s.weekdays {
        case Set(RuleSchedule.weekdayNumbers): days = "every day"
        case RuleSchedule.workdays: days = "on weekdays"
        case RuleSchedule.weekend: days = "on weekends"
        default: days = "on " + RuleText.days(s.weekdays)
        }
        let hours: String
        if s.start == s.end {
            hours = s.start == 0 ? "all day" : "for 24 hours from \(RuleText.time(s.start))"
        } else {
            hours = "from \(RuleText.time(s.start)) to \(RuleText.time(s.end))" + (s.end < s.start ? " the next day" : "")
        }
        return days + " " + hours
    }

    static func lifetime(_ l: RuleLifetime, app: AppMatcher) -> String {
        switch l {
        case .forever: return "from now on"
        case .untilQuit:
            if case .app(let ref) = app { return "until \(ref.name) quits" }
            return "until the app quits"
        case .untilLogout: return "until you log out"
        case .untilRestart: return "until the next restart"
        case .until(let d): return "until " + d.formatted(date: .abbreviated, time: .shortened)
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
            .help(lifetime.title)
        } else {
            Text(lifetime.title)
        }
    }
}
