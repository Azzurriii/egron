import Foundation
import Testing
@testable import EgronCore

@Suite("Tools inside application bundles") struct BundledToolTests {
    typealias F = Fx

    static func isTool(_ path: String, app: String = "/Applications/Xcode.app", inner: String? = nil) -> Bool {
        AppIdentityResolver.isBundledTool(URL(fileURLWithPath: path), in: URL(fileURLWithPath: app),
                                          innerBundle: URL(fileURLWithPath: inner ?? app))
    }

    @Test func onlyToolFoldersOutsideNestedBundlesCount() {
        #expect(Self.isTool("/Applications/Xcode.app/Contents/Developer/usr/libexec/git-core/git-remote-http"))
        #expect(Self.isTool("/Applications/Xcode.app/Contents/Resources/bin/tool"))
        #expect(!Self.isTool("/Applications/Xcode.app/Contents/MacOS/Xcode"))
        #expect(!Self.isTool("/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator",
                             inner: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app"))
    }

    static let xcode = AppRef(name: "Xcode", bundleID: "com.apple.dt.Xcode", teamID: "59GAB85EFG")
    static let git = AppIdentity(name: "git-remote-http", bundleID: "com.apple.git-remote-http",
                                 path: "/Applications/Xcode.app/Contents/Developer/usr/libexec/git-core/git-remote-http",
                                 signing: .apple, containerBundleID: "com.apple.dt.Xcode")

    @Test func theContainersAllowDoesNotCoverTheToolButItsDenyDoes() {
        let allow = F.rule(.allow, app: .app(Self.xcode))
        #expect(F.engine([allow], mode: .alert).evaluate(F.req(Self.git)).action == .ask)
        let deny = F.rule(.deny, app: .app(Self.xcode))
        #expect(F.engine([deny], mode: .silentAllow).evaluate(F.req(Self.git)).action == .deny)
    }

    @Test func aRuleForOnePortKeepsTheProtocol() throws {
        let alert = PendingAlert(app: Self.git, endpoint: Endpoint(host: "github.com", ip: "140.82.121.3", port: 443, transport: .tcp))
        let one = try #require(AlertDecision(action: .allow, serverScope: .host, notes: " git ").makeRule(for: alert, groupID: F.group.id))
        #expect(one.condition.transport == .tcp && one.condition.server == .host("github.com") && one.notes == "git")
        let any = try #require(AlertDecision(action: .allow, portScope: .any).makeRule(for: alert, groupID: F.group.id))
        #expect(any.condition.transport == .any)
    }
}
