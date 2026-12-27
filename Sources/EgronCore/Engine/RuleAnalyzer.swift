import Foundation

public enum RuleSuggestionKind: String, Sendable, Hashable, Codable {
    /// Every connection this rule matches is already decided the same way by a broader rule.
    case redundant
    case appMissing
    /// No match for 90 days.
    case unused
    /// Pinned to a program by path, and the program now at that path is different code (`AppRef.pinnedHash`).
    case programChanged

    public var tag: String {
        switch self {
        case .redundant: "Redundant"; case .appMissing: "App missing"; case .unused: "Unused 90 d"; case .programChanged: "Program changed"
        }
    }
}

public struct RuleSuggestion: Sendable, Hashable, Identifiable {
    public var ruleID: UUID
    public var kind: RuleSuggestionKind
    public var id: String { "\(ruleID)-\(kind.rawValue)" }
}

/// Housekeeping analysis behind "Tidy Up", plus the plain-language "How this rule is evaluated" text.
public enum RuleAnalyzer {
    /// Pairwise coverage depends on rule definitions and which rules have expired.
    /// App installation, program hashes and recent matches can change independently.
    public static func redundantRuleIDs(in rules: [Rule], now: Date) -> Set<UUID> {
        // Only an exact host or a parent domain can cover a named server, apart
        // from wildcard and Apple rules. Keep covers() as the final authority.
        var hosts: [String: [Int]] = [:], domains: [String: [Int]] = [:]
        var general: [Int] = [], networks: [Int] = [], countries: [Int] = []
        for (i, rule) in rules.enumerated() where rule.isEnabled && rule.exceptionForBlocklistID == nil && !rule.lifetime.isExpired(at: now) {
            switch rule.condition.server {
            case .host(let host): hosts[host, default: []].append(i)
            case .domain(let name): domains[DomainName.normalize(name), default: []].append(i)
            case .cidr: networks.append(i)
            case .country: countries.append(i)
            case .any, .appleDomains: general.append(i)
            }
        }
        func redundant(_ rule: Rule) -> Bool {
            func matches(_ indices: [Int]?) -> Bool {
                indices?.contains { rules[$0].id != rule.id && covers(rules[$0], rule) } == true
            }
            if matches(general) { return true }
            let name: String
            switch rule.condition.server {
            case .any, .appleDomains: return false
            case .cidr: return matches(networks)
            case .country: return matches(countries)
            case .host(let host):
                if matches(hosts[host]) { return true }
                name = host
            case .domain(let domain): name = domain
            }
            guard !domains.isEmpty else { return false }
            if name.utf8.count > 253 { return domains.values.contains(where: matches) }
            var suffix = DomainName.normalize(name)[...]
            while !suffix.isEmpty {
                if matches(domains[String(suffix)]) { return true }
                guard let dot = suffix.firstIndex(of: ".") else { break }
                suffix = suffix[suffix.index(after: dot)...]
            }
            return false
        }
        return Set(rules.compactMap { rule in
            rule.isEnabled && rule.exceptionForBlocklistID == nil && redundant(rule) ? rule.id : nil
        })
    }

    /// `appInstalled` reports whether a rule's app still exists, and `codeHash` the code directory hash of the file
    /// at a path now; both injectable for tests.
    public static func suggestions(rules: [Rule], groups: [RuleGroup], now: Date = Date(),
                                   redundantIDs: Set<UUID>? = nil,
                                   appInstalled: (AppRef) -> Bool = defaultAppInstalled,
                                   codeHash: (String) -> String? = AppIdentityResolver.codeHash(executablePath:)) -> [RuleSuggestion] {
        let redundant = redundantIDs ?? redundantRuleIDs(in: rules, now: now)
        var out: [RuleSuggestion] = []
        for r in rules {
            if case .app(let ref) = r.condition.app, !appInstalled(ref) { out.append(.init(ruleID: r.id, kind: .appMissing)) }
            else if case .app(let ref) = r.condition.app, ref.identifyBy == .path, let pin = ref.pinnedHash, let path = ref.path,
                    codeHash(path) != pin { out.append(.init(ruleID: r.id, kind: .programChanged)) }
            else if let last = r.lastMatchedAt, now.timeIntervalSince(last) > 90 * 86_400 { out.append(.init(ruleID: r.id, kind: .unused)) }
            else if redundant.contains(r.id) { out.append(.init(ruleID: r.id, kind: .redundant)) }
        }
        return out
    }

    public static func defaultAppInstalled(_ ref: AppRef) -> Bool {
        guard let path = ref.path else { return true }
        let bundlePath = path.components(separatedBy: ".app/").first.map { path.contains(".app/") ? $0 + ".app" : path } ?? path
        return FileManager.default.fileExists(atPath: bundlePath)
    }

    /// True when `broad` decides every connection `narrow` decides, the same way (same action, not narrower in any
    /// dimension). A priority rule is never covered by one that is not: it also beats blocklists and rules the broader
    /// one loses to. A scheduled rule covers only rules with the same schedule.
    public static func covers(_ broad: Rule, _ narrow: Rule) -> Bool {
        guard broad.action == narrow.action, broad.condition != narrow.condition, broad.exceptionForBlocklistID == nil,
              broad.isPriority || !narrow.isPriority,
              broad.schedule == nil || broad.schedule == narrow.schedule else { return false }
        let b = broad.condition, n = narrow.condition
        let appOK: Bool
        switch (b.app, n.app) {
        case (.any, _): appOK = true
        case (.app(let x), .app(let y)):
            appOK = x.isSameApp(as: y) && x.identifyBy == y.identifyBy && (x.pinnedHash == nil || x.pinnedHash == y.pinnedHash)
                && (x.appleSigningID == nil || x.appleSigningID == y.appleSigningID)
        case (.group(let x), .group(let y)): appOK = x == y
        case (.appleServices, .appleServices): appOK = true
        default: appOK = false
        }
        let serverOK: Bool
        switch (b.server, n.server) {
        case (.any, _): serverOK = true
        case (.domain(let d), .domain(let e)): serverOK = DomainName.matches(host: e, domain: d)
        case (.domain(let d), .host(let h)): serverOK = DomainName.matches(host: h, domain: d)
        case (.cidr(let x), .cidr(let y)): serverOK = x.covers(y)
        case (.country(let x), .country(let y)): serverOK = x.isSuperset(of: y)
        case (.host(let x), .host(let y)): serverOK = x == y
        case (.appleDomains, .appleDomains): serverOK = true
        case (.appleDomains, .domain(let h)), (.appleDomains, .host(let h)): serverOK = AppleServices.isAppleDomain(h)
        default: serverOK = false
        }
        let transportOK = b.transport == .any || b.transport == n.transport
        let directionOK = b.direction == .both || b.direction == n.direction
        let interfaceOK = b.interface == .any || b.interface == n.interface
        return appOK && serverOK && b.port.covers(n.port) && transportOK && directionOK && interfaceOK
    }

    /// "More specific than ‘Allow Slack → any server’, so it decides first." etc.
    public static func explanation(for rule: Rule, in rules: [Rule], groups: [RuleGroup], appGroups: [AppGroup] = [], title: ((Rule) -> String)? = nil,
                                   appInstalled: (AppRef) -> Bool = defaultAppInstalled) -> String {
        let ruleTitle = title ?? { $0.title(appGroups: appGroups) }
        var parts: [String] = []
        if !rule.isEnabled { return String(localized: "This rule is turned off, so connections fall through to the next rule or your mode.") }
        let group = groups.first { $0.id == rule.groupID }
        if let group, !group.isEnabled { return String(localized: "This rule’s group “\(group.name)” is turned off, so the rule does not apply.") }
        if case .app(let ref) = rule.condition.app, !appInstalled(ref) {
            return String(localized: "The app with this code signature is no longer installed, so this rule can’t match anything.")
        }
        let others = rules.filter { $0.id != rule.id && $0.isEnabled && !$0.lifetime.isExpired(at: Date()) }
        if rule.isPriority {
            let overridden = others.filter { !$0.isPriority && $0.action != rule.action && overlaps($0, rule) }.count
            parts.append(String(localized: "Priority rule: it decides before every rule that is not a priority rule, and before blocklists."))
            if overridden == 1 {
                parts.append(String(localized: "It overrides 1 rule with a different action."))
            } else if overridden > 1 {
                parts.append(String(localized: "It overrides \(overridden) rules with a different action."))
            }
        } else if let priority = others.first(where: { $0.isPriority && $0.action != rule.action && overlaps($0, rule) }) {
            parts.append(String(localized: "The priority rule “\(ruleTitle(priority))” decides first where both match."))
        }
        if let broader = others.first(where: { covers($0, rule) && $0.condition.specificity < rule.condition.specificity }) {
            parts.append(String(localized: "More specific than “\(ruleTitle(broader))”, so it decides first."))
        }
        if let redundant = others.first(where: { covers($0, rule) }) {
            parts.append(String(localized: "Every connection this rule matches is already decided the same way by “\(ruleTitle(redundant))”."))
        }
        let spec = rule.condition.specificity
        if let conflict = others.first(where: { $0.isPriority == rule.isPriority && $0.action != rule.action && $0.condition.specificity == spec && overlaps($0, rule) }) {
            parts.append(rule.action == .deny
                ? String(localized: "Conflicts with “\(ruleTitle(conflict))”. This rule wins because deny wins a tie.")
                : String(localized: "Conflicts with “\(ruleTitle(conflict))”, which wins because deny wins a tie."))
        }
        if parts.isEmpty { parts.append(spec.serverRank == 0 && spec.portRank == 0 ? String(localized: "Applies when no more specific rule matches.") : String(localized: "No other rule decides the same connections.")) }
        if rule.schedule != nil { parts.append(String(localized: "Outside its scheduled times, connections fall through to the next rule or your mode.")) }
        return parts.joined(separator: " ")
    }

    private static func overlaps(_ a: Rule, _ b: Rule) -> Bool { covers(a, b) || covers(b, a) || a.condition == b.condition
        || (a.condition.app == b.condition.app && a.condition.server == b.condition.server) }
}
