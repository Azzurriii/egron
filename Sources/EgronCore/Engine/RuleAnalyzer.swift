import Foundation

public enum RuleSuggestionKind: String, Sendable, Hashable, Codable {
    /// Every connection this rule matches is already decided the same way by a broader rule.
    case redundant
    case appMissing
    /// No match for 90 days.
    case unused
    /// Pinned to a program by path, and the program now at that path is different code (`AppRef.pinnedHash`).
    case programChanged
}

/// One fact about how a rule is evaluated next to the others. The app puts it into words.
public enum RuleFact: Sendable, Hashable {
    case ruleOff
    case groupOff(String)
    case appMissing
    /// A priority rule, with the number of rules it overrides that have a different action.
    case priority(overriding: Int)
    case priorityRuleDecidesFirst(Rule)
    case moreSpecific(than: Rule)
    case alreadyDecided(by: Rule)
    case winsTie(with: Rule)
    case losesTie(with: Rule)
    case lastResort
    case noOverlap
    case scheduled
}

public struct RuleSuggestion: Sendable, Hashable, Identifiable {
    public var ruleID: UUID
    public var kind: RuleSuggestionKind
    public var id: String { "\(ruleID)-\(kind.rawValue)" }
}

/// Housekeeping analysis behind "Tidy Up", plus the facts behind "How this rule is evaluated".
public enum RuleAnalyzer {
    /// The rules that can be deleted without changing a verdict. It depends on the rule definitions, the groups and
    /// profiles they apply in, and which rules have expired. App installation, program hashes and recent matches can
    /// change independently.
    /// - Parameter competing: Every rule the filter evaluates, when `rules` is only the part that can be edited.
    public static func redundantRuleIDs(in rules: [Rule], competing: [Rule]? = nil, groups: [RuleGroup] = [],
                                        profiles: [Profile] = [], now: Date) -> Set<UUID> {
        let context = Context(rules: competing ?? rules, groups: groups, profiles: profiles, now: now)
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
                indices?.contains { rules[$0].id != rule.id && context.replaces(rules[$0], rule) } == true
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

    /// What decides, besides `covers`, whether deleting a rule changes a verdict.
    private struct Context {
        let groups: [UUID: RuleGroup]
        let profiles: [Profile]
        /// The rules that can win over another, by action. A rule in a group that is off counts: it can be turned on.
        let candidates: [RuleAction: [Rule]]

        init(rules: [Rule], groups: [RuleGroup], profiles: [Profile], now: Date) {
            self.groups = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            self.profiles = profiles
            candidates = Dictionary(grouping: rules.filter { $0.isEnabled && !$0.lifetime.isExpired(at: now) }, by: \.action)
        }

        /// True when `broad` takes over every connection `narrow` decides once `narrow` is deleted.
        func replaces(_ broad: Rule, _ narrow: Rule) -> Bool {
            covers(broad, narrow) && lasts(broad, asLongAs: narrow) && applies(broad, whereverAppliesA: narrow)
                && !candidates.contains { action, rules in
                    action != narrow.action && rules.contains {
                        mayOverlap($0.condition, narrow.condition) && overrides(narrow, $0) && overrides($0, broad)
                    }
                }
        }

        private func overrides(_ a: Rule, _ b: Rule) -> Bool { RuleEngine.takesPrecedence(a, over: b) }

        private func lasts(_ broad: Rule, asLongAs narrow: Rule) -> Bool {
            switch (broad.lifetime, narrow.lifetime) {
            case (.forever, _): true
            case (.until(let a), .until(let b)): a >= b
            // "Until Quit" ends with the app each rule is for.
            case (.untilQuit, .untilQuit): broad.condition.app == narrow.condition.app
            default: broad.lifetime == narrow.lifetime
            }
        }

        private func applies(_ broad: Rule, whereverAppliesA narrow: Rule) -> Bool {
            broad.groupID == narrow.groupID || (groups[broad.groupID]?.isEnabled == true && profiles.allSatisfy {
                !$0.enabledGroupIDs.contains(narrow.groupID) || $0.enabledGroupIDs.contains(broad.groupID)
            })
        }
    }

    /// False only when no connection can match both conditions.
    private static func mayOverlap(_ a: RuleCondition, _ b: RuleCondition) -> Bool {
        if case .app(let x) = a.app, case .app(let y) = b.app, !x.isSameApp(as: y) { return false }
        let server: Bool = switch (a.server, b.server) {
        case (.host(let x), .host(let y)): x == y || DomainName.normalize(x) == DomainName.normalize(y)
        case (.domain(let d), .host(let h)), (.host(let h), .domain(let d)): DomainName.matches(host: h, domain: d)
        case (.domain(let x), .domain(let y)): DomainName.matches(host: x, domain: y) || DomainName.matches(host: y, domain: x)
        case (.appleDomains, .host(let h)), (.host(let h), .appleDomains): AppleServices.isAppleDomain(h)
        case (.cidr(let x), .cidr(let y)): x.covers(y) || y.covers(x)
        case (.country(let x), .country(let y)): !x.isDisjoint(with: y)
        default: true
        }
        let port: Bool = switch (a.port, b.port) {
        case (.range(let x, let y), .range(let z, let w)): max(min(x, y), min(z, w)) <= min(max(x, y), max(z, w))
        default: a.port.covers(b.port) || b.port.covers(a.port)
        }
        return server && port && (a.transport == .any || b.transport == .any || a.transport == b.transport)
            && (a.direction == .both || b.direction == .both || a.direction == b.direction)
            && (a.interface == .any || b.interface == .any || a.interface == b.interface)
    }

    /// `appInstalled` reports whether a rule's app still exists, and `codeHash` the code directory hash of the file
    /// at a path now; both injectable for tests.
    public static func suggestions(rules: [Rule], groups: [RuleGroup], profiles: [Profile] = [], now: Date = Date(),
                                   redundantIDs: Set<UUID>? = nil,
                                   appInstalled: (AppRef) -> Bool = defaultAppInstalled,
                                   codeHash: (String) -> String? = AppIdentityResolver.codeHash(executablePath:)) -> [RuleSuggestion] {
        let redundant = redundantIDs ?? redundantRuleIDs(in: rules, groups: groups, profiles: profiles, now: now)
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

    /// Looks only at the saved path. `AppModel` also finds an app that was moved.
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

    /// How `rule` is evaluated, in the order to tell it. Never empty.
    public static func facts(about rule: Rule, in rules: [Rule], groups: [RuleGroup], profiles: [Profile] = [], now: Date = Date(),
                             appInstalled: (AppRef) -> Bool = defaultAppInstalled) -> [RuleFact] {
        var facts: [RuleFact] = []
        if !rule.isEnabled { return [.ruleOff] }
        let group = groups.first { $0.id == rule.groupID }
        if let group, !group.isEnabled { return [.groupOff(group.name)] }
        if case .app(let ref) = rule.condition.app, !appInstalled(ref) { return [.appMissing] }
        let others = rules.filter { $0.id != rule.id && $0.isEnabled && !$0.lifetime.isExpired(at: now) }
        if rule.isPriority {
            facts.append(.priority(overriding: others.filter { !$0.isPriority && $0.action != rule.action && overlaps($0, rule) }.count))
        } else if let priority = others.first(where: { $0.isPriority && $0.action != rule.action && overlaps($0, rule) }) {
            facts.append(.priorityRuleDecidesFirst(priority))
        }
        if let broader = others.first(where: { covers($0, rule) && $0.condition.specificity < rule.condition.specificity }) {
            facts.append(.moreSpecific(than: broader))
        }
        let context = Context(rules: others, groups: groups, profiles: profiles, now: now)
        if let redundant = others.first(where: { context.replaces($0, rule) }) { facts.append(.alreadyDecided(by: redundant)) }
        let spec = rule.condition.specificity
        if let conflict = others.first(where: { $0.isPriority == rule.isPriority && $0.action != rule.action && $0.condition.specificity == spec && overlaps($0, rule) }) {
            facts.append(rule.action == .deny ? .winsTie(with: conflict) : .losesTie(with: conflict))
        }
        if facts.isEmpty { facts.append(spec.serverRank == 0 && spec.portRank == 0 ? .lastResort : .noOverlap) }
        if rule.schedule != nil { facts.append(.scheduled) }
        return facts
    }

    private static func overlaps(_ a: Rule, _ b: Rule) -> Bool { covers(a, b) || covers(b, a) || a.condition == b.condition
        || (a.condition.app == b.condition.app && a.condition.server == b.condition.server) }
}
