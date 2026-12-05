import Foundation

/// The built-in "Apple Services" and "Apple iCloud" rule groups, and the matcher for macOS background services.
///
/// The groups allow Apple's own domains for any app, plus DNS for the system resolver, so a new user is not asked
/// about every system connection. The matcher (`contains`) is not part of them: it covers any server, so it is only
/// used by rules a user writes.
///
/// A process counts when its code signature validates as Apple system software and its executable lives in a system
/// location that holds daemons, agents and frameworks. Left out on purpose:
/// * apps (any path with an `Applications` folder, which includes Safari, Mail and Messages and their widgets),
/// * general-purpose tools such as `curl`, `ssh`, `nc` (`/usr/bin`, `/bin`, `/sbin`, and any other `bin` folder),
/// * script interpreters that live in system frameworks (Tcl, Ruby, Perl, JavaScriptCore's `jsc`), whose own path is in a
///   system location even when they are started from `/usr/bin`,
/// * servers and relays that connect out on behalf of someone else (`sshd`, `httpd`, postfix, `slapd`, `ftp-proxy`),
/// * Safari's own cryptex (`Cryptexes/App`),
/// * WebKit's networking process, which carries the traffic of Safari and of every app that shows web content,
/// * `nsurlsessiond`, which runs background downloads and uploads for any app (otherwise an app denied everything could
///   still send data through a background `URLSession`),
/// * developer tools and Simulator runtimes (`/Library/Developer`).
/// Those still follow the operating mode like any other software.
public enum AppleServices {
    public static let groupID = UUID(uuidString: "A99E5E7C-0000-4000-8000-0000000A991E")!
    public static let legacyRuleID = UUID(uuidString: "A99E5E7C-0001-4000-8000-0000000A991E")!
    public static let groupName = "Apple Services"
    public static let title = "Apple services"

    static let systemLocations = ["/usr/libexec/", "/usr/sbin/", "/System/Library/", "/Library/Apple/"]
    /// The OS cryptex holds parts of the system (WebKit, Safari support frameworks) at the same layout as `/`.
    static let osCryptexRoots = ["/System/Volumes/Preboot/Cryptexes/OS", "/System/Cryptexes/OS"]
    static let excludedFragments = ["/WebKit.framework/", "/JavaScriptCore.framework/", "/Tcl.framework/", "/Ruby.framework/",
                                    "/Python.framework/", "/System/Library/Perl/", "/System/Library/Tcl/",
                                    "/usr/libexec/postfix/", "/usr/libexec/apache2/"]
    static let excludedExecutables: Set<String> = ["sshd", "sshd-session", "sshd-auth", "sftp-server", "ssh-keysign", "httpd",
                                                   "httpd-wrapper", "apachectl", "sendmail", "postfix", "ftp-proxy", "tftpd",
                                                   "slapd", "qlmanage", "nsurlsessiond"]

    public static func contains(_ app: AppIdentity) -> Bool {
        guard app.signing.kind == .appleSystem else { return false }
        var path = app.path
        if let root = osCryptexRoots.first(where: { path.hasPrefix($0 + "/") }) { path.removeFirst(root.count) }
        let components = path.split(separator: "/")
        guard systemLocations.contains(where: path.hasPrefix), let name = components.last,
              !components.contains(".."), !components.contains("Applications"), !components.contains("bin") else { return false }
        return !excludedExecutables.contains(String(name)) && !excludedFragments.contains(where: path.contains)
    }

    public static let iCloudGroupID = UUID(uuidString: "A99E5E7C-0000-4000-8000-0000000A991F")!
    public static let iCloudGroupName = "Apple iCloud"
    public static let dnsRuleID = UUID(uuidString: "A99E5E7C-0002-4000-8000-000000000000")!
    public static let domains = ["apple", "apple-cloudkit.com", "apple-mapkit.com", "apple.com", "apple.news",
                                 "cdn-apple.com", "mzstatic.com"]
    public static let iCloudDomains = ["icloud-content.com", "icloud.com"]
    static let systemResolverPath = "/usr/sbin/mDNSResponder"

    public static func group(sortOrder: Int) -> RuleGroup {
        RuleGroup(id: groupID, name: groupName, color: .gray, sortOrder: sortOrder)
    }

    public static func iCloudGroup(sortOrder: Int) -> RuleGroup {
        RuleGroup(id: iCloudGroupID, name: iCloudGroupName, color: .gray, sortOrder: sortOrder)
    }

    /// Any app to each Apple domain, and the system resolver on port 53.
    public static func rules(createdAt: Date) -> [Rule] {
        let allowed = domains.enumerated().map { index, domain in
            domainRule(domain, id: ruleID(2, index + 1), port: .any, groupID: groupID, sortOrder: index, createdAt: createdAt)
        }
        let resolver = AppRef(name: "mDNSResponder", path: systemResolverPath, identifyBy: .path)
        let dns = Rule(id: dnsRuleID, action: .allow,
                       condition: RuleCondition(app: .app(resolver), server: .any, port: .single(53), direction: .outgoing),
                       createdAt: createdAt, groupID: groupID, sortOrder: domains.count)
        return allowed + [dns]
    }

    public static func iCloudRules(createdAt: Date) -> [Rule] {
        iCloudDomains.enumerated().map { index, domain in
            domainRule(domain, id: ruleID(3, index + 1), port: .single(443), groupID: iCloudGroupID, sortOrder: index,
                       createdAt: createdAt)
        }
    }

    /// The single rule earlier versions put in the group: every background service to any server.
    public static func legacyRule(createdAt: Date) -> Rule {
        Rule(id: legacyRuleID,
             notes: "Background services that are part of macOS, such as iCloud, push notifications, time and software update. Apps you open, web content and command line tools are not included.",
             action: .allow, condition: RuleCondition(app: .appleServices, server: .any, port: .any, transport: .any, direction: .outgoing),
             createdAt: createdAt, groupID: groupID)
    }

    /// True for the earlier built-in rule as it was shipped and still switched on. An edited or disabled one is the user's.
    public static func isUntouchedLegacyRule(_ rule: Rule) -> Bool {
        let shipped = legacyRule(createdAt: rule.createdAt)
        return rule.id == shipped.id && rule.condition == shipped.condition && rule.action == shipped.action
            && rule.isEnabled && !rule.isPriority && rule.lifetime == shipped.lifetime
    }

    private static func ruleID(_ set: Int, _ index: Int) -> UUID {
        UUID(uuidString: String(format: "A99E5E7C-%04X-4000-8000-%012X", set, index))!
    }

    private static func domainRule(_ domain: String, id: UUID, port: PortMatcher, groupID: UUID, sortOrder: Int,
                                   createdAt: Date) -> Rule {
        Rule(id: id, action: .allow, condition: RuleCondition(server: .domain(domain), port: port, direction: .outgoing),
             createdAt: createdAt, groupID: groupID, sortOrder: sortOrder)
    }
}
