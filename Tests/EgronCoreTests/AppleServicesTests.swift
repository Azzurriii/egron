import Foundation
import Testing
@testable import EgronCore

@Suite("Apple Services") struct AppleServicesTests {
    typealias F = Fx

    static func apple(_ path: String, _ signing: CodeSigning = .apple) -> AppIdentity {
        AppIdentity(name: (path as NSString).lastPathComponent, path: path, signing: signing)
    }

    /// Paths taken from processes a real Mac reported.
    @Test(arguments: [
        "/usr/sbin/mDNSResponder",
        "/usr/libexec/trustd",
        "/usr/libexec/timed",
        "/System/Library/PrivateFrameworks/ApplePushService.framework/apsd",
        "/System/Library/PrivateFrameworks/CloudKitDaemon.framework/Support/cloudd",
        "/System/Library/CoreServices/Software Update.app/Contents/Resources/softwareupdated",
        "/System/Library/PrivateFrameworks/IDS.framework/identityservicesd.app/Contents/MacOS/identityservicesd",
        "/Library/Apple/System/Library/PrivateFrameworks/RemotePairing.framework/Versions/A/XPCServices/remotepairingd.xpc/Contents/MacOS/remotepairingd",
        "/System/Volumes/Preboot/Cryptexes/OS/System/Library/PrivateFrameworks/SafariPlatformSupport.framework/Versions/A/XPCServices/com.apple.SafariPlatformSupport.Helper.xpc/Contents/MacOS/com.apple.SafariPlatformSupport.Helper",
    ])
    func verifiedSystemServicesAreIncluded(path: String) {
        #expect(AppleServices.contains(Self.apple(path)))
    }

    @Test(arguments: [
        "/usr/bin/curl",
        "/usr/bin/ssh",
        "/usr/bin/python3",
        "/bin/zsh",
        "/sbin/ping",
        "/Applications/Safari.app/Contents/MacOS/Safari",
        "/System/Applications/Mail.app/Contents/MacOS/Mail",
        "/System/Applications/Weather.app/Contents/PlugIns/WeatherWidget.appex/Contents/MacOS/WeatherWidget",
        "/System/Library/CoreServices/Applications/Screen Sharing.app/Contents/MacOS/Screen Sharing",
        "/System/Volumes/Preboot/Cryptexes/App/usr/libexec/AuthenticationServicesAgent",
        "/System/Volumes/Preboot/Cryptexes/OS/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking",
        "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking",
        "/Library/Developer/CoreSimulator/Volumes/iOS/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS.simruntime/Contents/Resources/RuntimeRoot/usr/libexec/nsurlsessiond",
        "/System/Library/../../usr/bin/curl",
        // Where /usr/bin symlinks and shims really point.
        "/System/Library/Frameworks/Tcl.framework/Versions/8.5/tclsh8.5",
        "/System/Library/Frameworks/Ruby.framework/Versions/2.6/usr/bin/ruby",
        "/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc",
        "/System/Library/Tcl/bin/sdx",
        "/System/Library/Frameworks/QuickLook.framework/Versions/A/Resources/qlmanage.app/Contents/MacOS/qlmanage",
        // Servers and relays.
        "/usr/sbin/sshd",
        "/usr/libexec/sshd-session",
        "/usr/sbin/httpd",
        "/usr/sbin/sendmail",
        "/usr/libexec/postfix/smtp",
        "/usr/libexec/slapd",
        "/usr/libexec/ftp-proxy",
        // Runs background URLSession transfers for any app, which would otherwise get past that app's own rules.
        "/usr/libexec/nsurlsessiond",
        "",
    ])
    func appsToolsAndWebContentAreExcluded(path: String) {
        #expect(!AppleServices.contains(Self.apple(path)))
    }

    @Test func anythingNotSignedByAppleIsExcludedEvenAtASystemPath() {
        for signing in [CodeSigning.adHoc, CodeSigning(kind: .unsigned), .developer("Someone", team: "TEAM1")] {
            #expect(!AppleServices.contains(Self.apple("/usr/libexec/nsurlsessiond", signing)))
        }
    }

    // MARK: - Engine

    static let group = AppleServices.group(sortOrder: 1)
    static let rule = AppleServices.legacyRule(createdAt: Fx.t0)
    static let apsd = apple("/System/Library/PrivateFrameworks/ApplePushService.framework/apsd")
    static let curl = apple("/usr/bin/curl")

    func engine(_ extra: [Rule] = [], groups: [RuleGroup] = [Fx.group, group], blocklists: [Blocklist] = [], profile: Profile? = nil) -> RuleEngine {
        F.engine([Self.rule] + extra, groups: groups, blocklists: blocklists, profile: profile, mode: .alert)
    }

    @Test func verifiedDaemonIsAllowedByTheGroupRule() {
        let v = engine().evaluate(F.req(Self.apsd, host: "courier.push.apple.com", ip: "17.0.0.1"))
        #expect(v.action == .allow && v.source == .rule(AppleServices.legacyRuleID))
        #expect(v.reason == "Allow Apple services → any server")
    }

    @Test func excludedProcessesStillFollowTheMode() {
        let e = engine()
        #expect(e.evaluate(F.req(Self.curl, host: "example.com")).source == .modeDefault(.alert))
        #expect(e.evaluate(F.req(F.safari, host: "example.com")).source == .modeDefault(.alert))
        let spoofed = Self.apple("/System/Library/PrivateFrameworks/ApplePushService.framework/apsd", .adHoc)
        #expect(e.evaluate(F.req(spoofed, host: "courier.push.apple.com")).action == .ask)
    }

    @Test func incomingConnectionsAreNotCovered() {
        let p = Profile(name: "Home", incomingDefault: .deny, enabledGroupIDs: [F.group.id, Self.group.id])
        let e = RuleEngine(rules: [Self.rule], groups: [F.group, Self.group], profile: p, mode: .alert, allowIncomingFromLocalNetwork: false)
        #expect(e.evaluate(F.req(Self.apsd, host: nil, ip: "203.0.113.9", direction: .incoming)).action == .deny)
    }

    @Test func turningTheGroupOffOrLeavingItOutOfTheProfileFallsBackToTheMode() {
        var off = Self.group; off.isEnabled = false
        #expect(engine(groups: [F.group, off]).evaluate(F.req(Self.apsd)).action == .ask)
        let p = Profile(name: "Strict", enabledGroupIDs: [F.group.id])
        #expect(engine(profile: p).evaluate(F.req(Self.apsd)).action == .ask)
    }

    @Test func userRulesStillWin() {
        let denyApp = F.rule(.deny, app: .app(AppRef(name: "apsd", path: Self.apsd.path, identifyBy: .path)))
        #expect(engine([denyApp]).evaluate(F.req(Self.apsd)).source == .rule(denyApp.id))
        let denyHost = F.rule(.deny, server: .domain("metrics.apple.example"))
        #expect(engine([denyHost]).evaluate(F.req(Self.apsd, host: "x.metrics.apple.example")).action == .deny)
        // Same specificity, user deny in another group: deny wins the tie.
        let denyAllApple = F.rule(.deny, app: .appleServices)
        #expect(engine([denyAllApple]).evaluate(F.req(Self.apsd)).action == .deny)
        // A narrowed copy (one domain) is more specific than the broad rule.
        var narrowed = Self.rule; narrowed.id = UUID(); narrowed.action = .ask; narrowed.condition.server = .domain("icloud.com")
        #expect(engine([narrowed]).evaluate(F.req(Self.apsd, host: "p1.icloud.com")).action == .ask)
    }

    @Test func blocklistedTrackersStayBlocked() {
        let list = F.blocklist(["*.analytics.apple.example"])
        let v = engine(blocklists: [list]).evaluate(F.req(Self.apsd, host: "xp.analytics.apple.example"))
        #expect(v.action == .deny)
        if case .blocklist = v.source {} else { Issue.record("expected the blocklist to decide, got \(v.source)") }
    }

    @Test func matcherRoundTripsThroughJSON() throws {
        let data = try JSONEncoder().encode(Self.rule)
        #expect(String(decoding: data, as: UTF8.self).contains(#""kind":"appleServices""#))
        #expect(try JSONDecoder().decode(Rule.self, from: data) == Self.rule)
    }

    @Test func tidyUpDoesNotFlagTheBuiltInRule() {
        let mine = F.rule(.allow, app: .app(AppRef(name: "Slack", bundleID: "com.tinyspeck.slackmacgap")))
        let s = RuleAnalyzer.suggestions(rules: [Self.rule, mine], groups: [F.group, Self.group], now: F.t0, appInstalled: { _ in true })
        #expect(s.isEmpty)
        #expect(RuleAnalyzer.covers(F.rule(.allow), Self.rule))
    }

    // MARK: - Built-in domain rules

    @Test func builtInRulesAllowOnlyAppleDomainsAndSystemDNS() {
        let iCloud = AppleServices.iCloudGroup(sortOrder: 2)
        let e = F.engine(AppleServices.rules(createdAt: F.t0) + AppleServices.iCloudRules(createdAt: F.t0),
                         groups: [Self.group, iCloud], mode: .alert)
        for host in ["courier.push.apple.com", "bag.itunes.apple", "is1-ssl.mzstatic.com"] {
            #expect(e.evaluate(F.req(Self.apsd, host: host)).action == .allow)
        }
        #expect(e.evaluate(F.req(Self.curl, host: "p1.icloud.com", port: 443)).action == .allow)
        #expect(e.evaluate(F.req(Self.curl, host: "p1.icloud.com", port: 80)).action == .ask)
        #expect(e.evaluate(F.req(Self.apsd, host: "example.com")).action == .ask)
        #expect(e.evaluate(F.req(Self.apsd, host: "notapple.com")).action == .ask)
        let resolver = Self.apple("/usr/sbin/mDNSResponder")
        #expect(e.evaluate(F.req(resolver, host: nil, ip: "192.168.1.1", port: 53)).action == .allow)
        #expect(e.evaluate(F.req(resolver, host: nil, ip: "203.0.113.9", port: 443)).action == .ask)
    }

    @Test func onlyTheShippedLegacyRuleIsRecognised() {
        #expect(AppleServices.isUntouchedLegacyRule(Self.rule))
        var narrowed = Self.rule; narrowed.condition.server = .domain("icloud.com")
        var off = Self.rule; off.isEnabled = false
        #expect(!AppleServices.isUntouchedLegacyRule(narrowed) && !AppleServices.isUntouchedLegacyRule(off))
    }
}
