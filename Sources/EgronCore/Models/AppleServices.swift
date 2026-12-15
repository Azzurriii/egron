import Foundation

/// The background services that are part of macOS (iCloud, push notifications, time, software update, Bonjour…) and
/// the built-in "Apple Services" rule group that allows them, so a new user is not asked about every one of them.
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
///   still send data through a background `URLSession`); it counts only for connections to `domains` (`matches`),
/// * developer tools and Simulator runtimes (`/Library/Developer`).
/// Those still follow the operating mode like any other software.
///
/// The update brains macOS downloads as assets and stages outside the system locations before it runs them are
/// included by executable name (`updateBrains`); they are Apple signed and carry launch constraints, so a copy elsewhere
/// does not run.
public enum AppleServices {
    public static let groupID = UUID(uuidString: "A99E5E7C-0000-4000-8000-0000000A991E")!
    public static let ruleID = UUID(uuidString: "A99E5E7C-0001-4000-8000-0000000A991E")!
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
    /// Software update's helpers, which download and prepare macOS and recoveryOS updates.
    static let updateBrains: Set<String> = ["com.apple.MobileSoftwareUpdate.UpdateBrainService", "com.apple.NRD.UpdateBrainService"]
    /// Runs background `URLSession` transfers, its own (software update, iCloud) and those of any app.
    public static let sessionDaemonPath = "/usr/libexec/nsurlsessiond"

    /// The domains "Only Apple domains" allows (`ServerMatcher.appleDomains`), each with its subdomains.
    public static let domains = ["apple", "apple.com", "apple-cloudkit.com", "apple-mapkit.com", "cdn-apple.com", "mzstatic.com",
                                 "apple.news", "icloud.com", "icloud-content.com", "aaplimg.com"]

    /// `host` is one of `domains` or a subdomain of one.
    public static func isAppleDomain(_ host: String) -> Bool {
        domains.contains { DomainName.matches(host: host, domain: $0) }
    }

    /// Whether `AppMatcher.appleServices` matches a connection: one of the services, or `nsurlsessiond` reaching `domains`.
    public static func matches(_ app: AppIdentity, host: String?) -> Bool {
        if isSessionDaemon(app) { return host.map(isAppleDomain) ?? false }
        return contains(app)
    }

    /// Apple's own `nsurlsessiond`.
    public static func isSessionDaemon(_ app: AppIdentity) -> Bool {
        app.signing.kind == .appleSystem && app.path == sessionDaemonPath
    }

    public static func contains(_ app: AppIdentity) -> Bool {
        guard app.signing.kind == .appleSystem else { return false }
        if let name = app.path.split(separator: "/").last, updateBrains.contains(String(name)) { return true }
        var path = app.path
        if let root = osCryptexRoots.first(where: { path.hasPrefix($0 + "/") }) { path.removeFirst(root.count) }
        let components = path.split(separator: "/")
        guard systemLocations.contains(where: path.hasPrefix), let name = components.last,
              !components.contains(".."), !components.contains("Applications"), !components.contains("bin") else { return false }
        return !excludedExecutables.contains(String(name)) && !excludedFragments.contains(where: path.contains)
    }

    public static func group(sortOrder: Int) -> RuleGroup {
        RuleGroup(id: groupID, name: groupName, color: .gray, sortOrder: sortOrder)
    }

    public static func rule(createdAt: Date) -> Rule {
        Rule(id: ruleID,
             notes: "Background services that are part of macOS, such as iCloud, push notifications, time and software update. Apps you open, web content and command line tools are not included.",
             action: .allow, condition: RuleCondition(app: .appleServices, server: .any, port: .any, transport: .any, direction: .outgoing),
             createdAt: createdAt, groupID: groupID)
    }
}
