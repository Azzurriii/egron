import Foundation
import Testing
@testable import EgronCore

@Suite("Domain and address matching") struct MatchingTests {
    @Test func domainMatchesSubdomainsButNotLookalikes() {
        #expect(DomainName.matches(host: "slack.com", domain: "slack.com"))
        #expect(DomainName.matches(host: "a.b.slack.com", domain: "slack.com"))
        #expect(!DomainName.matches(host: "notslack.com", domain: "slack.com"))
        #expect(!DomainName.matches(host: "slack.com.evil.example", domain: "slack.com"))
        #expect(DomainName.matches(host: "WSS.Slack.COM.", domain: "slack.com"))
        #expect(!DomainName.matches(host: "com", domain: "slack.com"))
        #expect(!DomainName.matches(host: "slack.com", domain: ""))
    }

    @Test func baseDomain() {
        #expect(DomainName.baseDomain(of: "wss-primary.slack.com") == "slack.com")
        #expect(DomainName.baseDomain(of: "slack.com") == "slack.com")
        #expect(DomainName.baseDomain(of: "www.bbc.co.uk") == "bbc.co.uk")
        #expect(DomainName.baseDomain(of: "203.0.113.5") == "203.0.113.5")
    }

    @Test func cidrV4() throws {
        let net = try #require(CIDR("10.0.0.0/8"))
        #expect(net.contains(IPAddress("10.255.1.2")!))
        #expect(!net.contains(IPAddress("11.0.0.1")!))
        let odd = try #require(CIDR("192.168.1.130/25"))
        #expect(odd.contains(IPAddress("192.168.1.200")!))
        #expect(!odd.contains(IPAddress("192.168.1.5")!))
        let all = try #require(CIDR("0.0.0.0/0"))
        #expect(all.contains(IPAddress("8.8.8.8")!))
        let single = try #require(CIDR("203.0.113.9"))
        #expect(single.isSingleAddress && single.prefixLength == 32)
    }

    @Test func cidrV6AndFamilies() throws {
        let net = try #require(CIDR("2001:db8::/32"))
        #expect(net.contains(IPAddress("2001:db8:ffff::1")!))
        #expect(!net.contains(IPAddress("2001:db9::1")!))
        #expect(!net.contains(IPAddress("10.0.0.1")!))          // family mismatch
        #expect(!CIDR("10.0.0.0/8")!.contains(IPAddress("2001:db8::1")!))
        #expect(IPAddress("::ffff:10.1.2.3") == IPAddress("10.1.2.3"))   // mapped addresses normalise to v4
    }

    @Test func invalidInputIsRejected() {
        #expect(CIDR("10.0.0.0/33") == nil)
        #expect(CIDR("10.0.0/8") == nil)
        #expect(CIDR("foo/8") == nil)
        #expect(IPAddress("999.1.1.1") == nil)
        #expect(BlocklistEntry("not a domain") == nil)
        #expect(BlocklistEntry("*.com") == nil)
        #expect(BlocklistEntry("*.Example.COM")?.value == "*.example.com")
        #expect(BlocklistEntry("1.2.3.4/24")?.kind == .cidr)
    }

    @Test func cidrRulesMatchRequestAddress() {
        let ssh = Fx.rule(.allow, server: .cidr(CIDR("10.0.0.0/8")!), port: .single(22), transport: .tcp)
        let e = Fx.engine([ssh], mode: .silentDeny)
        #expect(e.evaluate(Fx.req(Fx.node, host: nil, ip: "10.20.30.40", port: 22)).action == .allow)
        #expect(e.evaluate(Fx.req(Fx.node, host: nil, ip: "10.20.30.40", port: 23)).action == .deny)
        #expect(e.evaluate(Fx.req(Fx.node, host: nil, ip: "11.20.30.40", port: 22)).action == .deny)
        // A hostname-only request (no address) cannot match an address rule.
        #expect(e.evaluate(Fx.req(Fx.node, host: "example.com", ip: nil, port: 22)).action == .deny)
    }

    @Test func portMatchers() {
        #expect(PortMatcher.any.matches(1))
        #expect(PortMatcher.single(443).matches(443) && !PortMatcher.single(443).matches(80))
        #expect(PortMatcher.range(8000, 8100).matches(8050) && !PortMatcher.range(8000, 8100).matches(8101))
    }

    @Test func ruleCodableRoundTrip() throws {
        let rule = Fx.rule(.deny, app: .app(Fx.slack.ref()), server: .cidr(CIDR("2001:db8::/32")!), port: .range(1, 9),
                           lifetime: .until(Fx.t0))
        let data = try JSONEncoder().encode(rule)
        #expect(try JSONDecoder().decode(Rule.self, from: data) == rule)
        let bad = String(data: data, encoding: .utf8)!.replacingOccurrences(of: "2001:db8::", with: "banana")
        #expect(throws: (any Error).self) { try JSONDecoder().decode(Rule.self, from: Data(bad.utf8)) }
    }
}
