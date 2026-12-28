import Foundation
import EgronCore

/// Working copy of a rule. User-typed text (server, ports) stays text until `build` turns it into a rule or into
/// readable errors, never a silent fallback.
struct RuleDraft {
    enum AppKind: Hashable { case any, app, group, appleServices }
    enum ServerKind: Hashable { case any, domain, host, address, country, appleDomains }
    enum PortKind: Hashable { case any, single, range }
    enum InterfaceKind: Hashable { case any, kind, named }
    enum LifetimeChoice: Hashable { case forever, untilQuit, untilLogout, untilRestart, duration(TimeInterval), until }

    /// Identity, statistics and flags the editor does not change.
    var base: Rule

    var action: RuleAction
    var appKind: AppKind
    var appRef: AppRef?
    var identifyBy: IdentifyBy
    var appGroupID: UUID?

    var direction: DirectionMatcher
    var serverKind: ServerKind
    var serverText: String
    /// ISO 3166 alpha-2 codes.
    var countries: Set<String> = []
    var portKind: PortKind
    var portText: String
    var portEndText: String
    var transport: TransportMatcher
    var interfaceKind: InterfaceKind
    var interfaceType: NetworkInterface.Kind
    var interfaceName: String

    var lifetime: LifetimeChoice
    var untilDate: Date

    /// Applies only at the chosen times (`Rule.schedule`).
    var isScheduled: Bool
    var weekdays: Set<Int>
    /// Only the hour and minute of these are used, in the Mac's time zone.
    var startTime: Date
    var endTime: Date

    var groupID: UUID
    var name: String
    var notes: String
    var isEnabled: Bool
    /// Decides before every rule that is not a priority rule, and before blocklists.
    var isPriority: Bool
    /// Identified by path: keep matching when the program at the path is replaced (no pinned code hash).
    var allowUpdatesAtPath: Bool

    init(rule: Rule, now: Date = Date()) {
        base = rule
        action = rule.action
        let c = rule.condition
        switch c.app {
        case .any: appKind = .any; appRef = nil; appGroupID = nil; identifyBy = .signature
        case .app(let ref): appKind = .app; appRef = ref; appGroupID = nil; identifyBy = ref.identifyBy
        case .group(let id): appKind = .group; appRef = nil; appGroupID = id; identifyBy = .signature
        case .appleServices: appKind = .appleServices; appRef = nil; appGroupID = nil; identifyBy = .signature
        }
        direction = c.direction
        switch c.server {
        case .any: serverKind = .any; serverText = ""
        case .domain(let d): serverKind = .domain; serverText = d
        case .host(let h): serverKind = .host; serverText = h
        case .cidr(let r): serverKind = .address; serverText = r.description
        case .country(let codes): serverKind = .country; serverText = ""; countries = codes
        case .appleDomains: serverKind = .appleDomains; serverText = ""
        }
        switch c.port {
        case .any: portKind = .any; portText = ""; portEndText = ""
        case .single(let p): portKind = .single; portText = String(p); portEndText = ""
        case .range(let a, let b): portKind = .range; portText = String(a); portEndText = String(b)
        }
        transport = c.transport
        switch c.interface {
        case .any: interfaceKind = .any; interfaceType = .wifi; interfaceName = ""
        case .kind(let k): interfaceKind = .kind; interfaceType = k; interfaceName = ""
        case .named(let n): interfaceKind = .named; interfaceType = .wifi; interfaceName = n
        }
        switch rule.lifetime {
        case .forever: lifetime = .forever; untilDate = now.addingTimeInterval(86_400)
        case .untilQuit: lifetime = .untilQuit; untilDate = now.addingTimeInterval(86_400)
        case .untilLogout: lifetime = .untilLogout; untilDate = now.addingTimeInterval(86_400)
        case .untilRestart: lifetime = .untilRestart; untilDate = now.addingTimeInterval(86_400)
        case .until(let d): lifetime = .until; untilDate = d
        }
        let schedule = rule.schedule ?? RuleSchedule(weekdays: RuleSchedule.workdays, start: 9 * 60, end: 17 * 60)
        isScheduled = rule.schedule != nil
        weekdays = schedule.weekdays
        startTime = Self.time(minutes: schedule.start)
        endTime = Self.time(minutes: schedule.end)
        groupID = rule.groupID
        name = rule.name
        notes = rule.notes
        isEnabled = rule.isEnabled
        isPriority = rule.isPriority
        if case .app(let ref) = c.app { allowUpdatesAtPath = ref.identifyBy == .path && ref.isUnpinned } else { allowUpdatesAtPath = false }
    }

    func generatedTitle(appGroups: [AppGroup], now: Date = Date()) -> String {
        guard case .success(let r) = build(now: now) else { return "" }
        return r.localizedTitle(appGroups: appGroups)
    }

    /// A time limit counts from saving, so the sentence names the duration rather than an end date.
    var lifetimePhrase: String? {
        if case .duration(let d) = lifetime { return TimeText.durationPhrase(d) }
        return nil
    }

    /// The signature of the program at a path; injectable for tests.
    var fileSigning: (String) -> CodeSigning = AppIdentityResolver.fileSigning(executablePath:)
    /// `build()` runs on every render of the editor; the file's signature is read once per path.
    private let signingMemo = SigningMemo()

    private final class SigningMemo {
        var path: String?
        var signing = CodeSigning(kind: .unsigned)
    }

    private func pathSigning(_ path: String) -> CodeSigning {
        if signingMemo.path != path { signingMemo.path = path; signingMemo.signing = fileSigning(path) }
        return signingMemo.signing
    }

    func build(now: Date = Date()) -> Result<Rule, DraftErrors> {
        var errors: [String] = []

        let app: AppMatcher
        switch appKind {
        case .any: app = .any
        case .app:
            if var ref = appRef {
                ref.identifyBy = ref.bundleID == nil ? .path : identifyBy
                if ref.identifyBy == .path && ref.path == nil { errors.append(String(localized: "This application has no known file path, so it can’t be identified by path.")) }
                if ref.identifyBy == .path, !allowUpdatesAtPath, let path = ref.path {
                    // Pinned to the program as it is now, unless the rule already names a build or an Apple program.
                    if ref.isUnpinned { ref.pin(to: pathSigning(path)) }
                } else {
                    ref.pinnedHash = nil; ref.appleSigningID = nil
                }
                app = .app(ref)
            } else { errors.append(String(localized: "Choose an application.")); app = .any }
        case .group:
            if let id = appGroupID { app = .group(id) } else { errors.append(String(localized: "Choose an application group.")); app = .any }
        case .appleServices: app = .appleServices
        }

        let server: ServerMatcher
        let text = serverText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch serverKind {
        case .any: server = .any
        case .appleDomains: server = .appleDomains
        case .country:
            if countries.isEmpty { errors.append(String(localized: "Choose at least one country.")); server = .any } else { server = .country(countries) }
        case .domain, .host:
            let isDomain = serverKind == .domain
            var value = DomainName.normalize(text)
            if isDomain, value.hasPrefix("*.") { value.removeFirst(2) }
            if value.isEmpty {
                errors.append(isDomain ? String(localized: "Enter a domain, for example slack.com.") : String(localized: "Enter a host name, for example wss-primary.slack.com."))
                server = .any
            } else if IPAddress(value) != nil || CIDR(value) != nil {
                errors.append(String(localized: "“\(value)” is an IP address. Use “IP / Range” for addresses."))
                server = .any
            } else if !DomainName.isValid(value) {
                errors.append(isDomain ? String(localized: "“\(value)” is not a valid domain. Use letters, digits, hyphens and dots.")
                                       : String(localized: "“\(value)” is not a valid host name. Use letters, digits, hyphens and dots."))
                server = .any
            } else {
                server = isDomain ? .domain(value) : .host(value)
            }
        case .address:
            if text.isEmpty { errors.append(String(localized: "Enter an IP address or a range such as 10.0.0.0/8.")); server = .any }
            else if let cidr = CIDR(text) { server = .cidr(cidr) }
            else { errors.append(String(localized: "“\(text)” is not an IPv4 or IPv6 address or range (for example 203.0.113.0/24).")); server = .any }
        }

        let port: PortMatcher
        switch portKind {
        case .any: port = .any
        case .single:
            if let p = Self.parsePort(portText) { port = .single(p) } else { errors.append(String(localized: "Enter a port from 1 to 65535.")); port = .any }
        case .range:
            if let a = Self.parsePort(portText), let b = Self.parsePort(portEndText) { port = .range(a, b) }
            else { errors.append(String(localized: "Enter both ends of the port range, each from 1 to 65535.")); port = .any }
        }

        let interface: InterfaceMatcher
        switch interfaceKind {
        case .any: interface = .any
        case .kind: interface = .kind(interfaceType)
        case .named:
            let n = interfaceName.trimmingCharacters(in: .whitespacesAndNewlines)
            if n.isEmpty { errors.append(String(localized: "Enter an interface name, for example en0.")); interface = .any } else { interface = .named(n) }
        }

        let life: RuleLifetime
        switch lifetime {
        case .forever: life = .forever
        case .untilQuit:
            life = .untilQuit
            if appKind != .app { errors.append(String(localized: "“Until Quit” needs a specific application.")) }
        case .untilLogout: life = .untilLogout
        case .untilRestart: life = .untilRestart
        case .duration(let d): life = .until(now.addingTimeInterval(d))
        case .until:
            life = .until(untilDate)
            if untilDate <= now { errors.append(String(localized: "The expiry date must be in the future.")) }
        }

        if isScheduled && weekdays.isEmpty { errors.append(String(localized: "Choose at least one day.")) }

        guard errors.isEmpty else { return .failure(DraftErrors(messages: errors)) }

        var rule = base
        rule.action = action
        rule.condition = RuleCondition(app: app, server: server, port: port, transport: transport, direction: direction, interface: interface)
        rule.lifetime = life
        rule.groupID = groupID
        rule.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        rule.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        rule.isEnabled = isEnabled
        rule.isPriority = isPriority
        rule.schedule = isScheduled
            ? RuleSchedule(weekdays: weekdays, start: Self.minutes(of: startTime), end: Self.minutes(of: endTime)) : nil
        return .success(rule)
    }

    /// Minutes after midnight of a time of day, in the Mac's calendar.
    static func minutes(of date: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// `minutes` after midnight on 1 January 2001, a day with no daylight saving change, for a time picker.
    static func time(minutes: Int, calendar: Calendar = .current) -> Date {
        calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: minutes / 60, minute: minutes % 60)) ?? Date()
    }

    static func parsePort(_ text: String) -> UInt16? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let v = UInt16(t), v >= 1 else { return nil }
        return v
    }
}

struct DraftErrors: Error, Equatable {
    var messages: [String]
}
