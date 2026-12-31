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
        #expect(DomainName.baseDomain(of: "api.shop.com.tr") == "shop.com.tr")
        #expect(DomainName.baseDomain(of: "www.bank.co.id") == "bank.co.id")
        #expect(DomainName.baseDomain(of: "api.example.co") == "example.co")
        // Names shared by unrelated parties never become "any server in" the provider.
        #expect(DomainName.baseDomain(of: "user.github.io") == "user.github.io")
        #expect(DomainName.baseDomain(of: "cdn.user.github.io") == "cdn.user.github.io")
        #expect(DomainName.baseDomain(of: "evil-bucket.s3.amazonaws.com") == "evil-bucket.s3.amazonaws.com")
        #expect(DomainName.baseDomain(of: "d111111abcdef8.cloudfront.net") == "d111111abcdef8.cloudfront.net")
        #expect(DomainName.baseDomain(of: "github.io") == "github.io")
    }

    /// A DNS response the way a resolver sends it: one question, answers that point back at it by compression.
    private func dnsResponse(_ name: String, flags: [UInt8] = [0x81, 0x80], records: [(type: UInt8, data: [UInt8])]) -> Data {
        var m: [UInt8] = [0x12, 0x34] + flags + [0, 1, 0, UInt8(records.count), 0, 0, 0, 0]
        for label in name.split(separator: ".") { m.append(UInt8(label.utf8.count)); m += Array(label.utf8) }
        m += [0, 0, 1, 0, 1]
        for r in records {
            m += [0xc0, 0x0c, 0, r.type, 0, 1, 0, 0, 0, 60, 0, UInt8(r.data.count)] + r.data
        }
        return Data(m)
    }

    @Test func dnsAnswersGiveTheAddressesOfTheNameAskedFor() throws {
        let cname: [UInt8] = [3] + Array("cdn".utf8) + [0xc0, 0x0c]   // cdn.<question name>
        let v6: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1]
        let data = dnsResponse("Tracker.Example", records: [(5, cname), (1, [203, 0, 113, 7]), (28, v6), (16, [1, 65])])
        let answer = try #require(DNSMessage.answers(in: data))
        #expect(answer.name == "tracker.example" && answer.addresses == ["203.0.113.7", "2001:db8::1"])

        #expect(DNSMessage.answers(in: dnsResponse("a.example", flags: [0x01, 0x00], records: [(1, [1, 2, 3, 4])])) == nil)
        #expect(DNSMessage.answers(in: dnsResponse("a.example", flags: [0x81, 0x83], records: [(1, [1, 2, 3, 4])])) == nil)
        #expect(DNSMessage.answers(in: dnsResponse("a.example", records: [(5, cname)])) == nil)
        #expect(DNSMessage.answers(in: data.prefix(20)) == nil && DNSMessage.answers(in: Data()) == nil)
        #expect(DNSMessage.answers(in: data.prefix(data.count - 3))?.addresses == ["203.0.113.7", "2001:db8::1"])   // a cut-off last record is ignored
        var loop = [UInt8](dnsResponse("a.example", records: [(1, [1, 2, 3, 4])]))
        loop[12] = 0xc0; loop[13] = 0x0c
        #expect(DNSMessage.answers(in: Data(loop)) == nil)
        for seed in 0..<200 {
            var bytes = [UInt8](data)
            for i in stride(from: seed % 7, to: bytes.count, by: 5) { bytes[i] = UInt8(truncatingIfNeeded: seed &* 31 &+ i) }
            _ = DNSMessage.answers(in: Data(bytes))
        }
    }

    @Test func resolvedNamesAreRememberedForAWhileAndBounded() {
        var cache = HostNameCache(capacity: 16, lifetime: 100)
        let t0 = Date(timeIntervalSince1970: 1_000)
        cache.record(name: "a.example", addresses: ["203.0.113.1", "203.0.113.2"], at: t0)
        #expect(cache.name(for: "203.0.113.2", at: t0.addingTimeInterval(99)) == "a.example")
        #expect(cache.name(for: "203.0.113.2", at: t0.addingTimeInterval(101)) == nil && cache.name(for: "198.51.100.1", at: t0) == nil)
        cache.record(name: "b.example", addresses: ["203.0.113.1"], at: t0.addingTimeInterval(5))
        #expect(cache.name(for: "203.0.113.1", at: t0.addingTimeInterval(6)) == "b.example")
        for i in 0..<100 { cache.record(name: "h\(i).example", addresses: ["198.51.100.\(i)"], at: t0.addingTimeInterval(10 + Double(i))) }
        #expect(cache.count <= 16 && cache.name(for: "198.51.100.99", at: t0.addingTimeInterval(110)) == "h99.example")
    }

    @Test func publicSuffixRulesDecideTheRegistrableDomain() {
        let list = PublicSuffixList(text: """
        // comment
        com
        uk
        co.uk
        *.ck
        !www.ck
        jp
        *.kawasaki.jp
        !city.kawasaki.jp
        github.io   trailing text is not part of the rule
        s3.amazonaws.com
        食狮.com.cn
        """)
        #expect(list.count == 11)
        #expect(list.registrableDomain(of: "a.b.example.com") == "example.com")
        #expect(list.registrableDomain(of: "www.bbc.co.uk") == "bbc.co.uk" && list.registrableDomain(of: "co.uk") == "co.uk")
        #expect(list.registrableDomain(of: "a.shop.anything.ck") == "shop.anything.ck")
        #expect(list.registrableDomain(of: "a.www.ck") == "www.ck")
        #expect(list.registrableDomain(of: "x.city.kawasaki.jp") == "city.kawasaki.jp")
        #expect(list.registrableDomain(of: "x.y.ward.kawasaki.jp") == "y.ward.kawasaki.jp")
        #expect(list.registrableDomain(of: "cdn.user.github.io") == "user.github.io")
        #expect(list.registrableDomain(of: "bucket.s3.amazonaws.com") == "bucket.s3.amazonaws.com")
        #expect(list.registrableDomain(of: "a.b.unlisted") == "b.unlisted" && list.registrableDomain(of: "localhost") == "localhost")
        #expect(list.registrableDomain(of: "a.shop.xn--85x722f.com.cn") == "shop.xn--85x722f.com.cn")   // Unicode rule, ASCII host
    }

    @Test func theBundledPublicSuffixListParses() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Domains/public_suffix_list.dat")
        let list = try PublicSuffixList(url: url)
        #expect(list.count > 9000)
        #expect(list.registrableDomain(of: "wss-primary.slack.com") == "slack.com")
        #expect(list.registrableDomain(of: "api.shop.com.tr") == "shop.com.tr")
        #expect(list.registrableDomain(of: "cdn.user.github.io") == "user.github.io")
        #expect(list.registrableDomain(of: "d111111abcdef8.cloudfront.net") == "d111111abcdef8.cloudfront.net")
        #expect(list.registrableDomain(of: "www.city.kawasaki.jp") == "city.kawasaki.jp")
    }

    @Test func aBundleIdentifierAloneDoesNotMatchASignedAppsRule() {
        let slack = AppIdentity(name: "Slack", bundleID: "com.example.chat", path: "/Applications/Chat.app/Contents/MacOS/Chat",
                                signing: .developer("Example Inc", team: "TEAM123"))
        let rule = slack.ref()
        #expect(rule.identifyBy == .signature && rule.matches(slack))
        var copy = slack
        copy.path = "/tmp/Chat.app/Contents/MacOS/Chat"
        for signing in [CodeSigning(kind: .unsigned), .adHoc, CodeSigning(kind: .unsigned, signerName: "Example Inc", teamID: "TEAM123"),
                        .developer("Somebody Else", team: "OTHER99"), .apple] {
            copy.signing = signing
            #expect(!rule.matches(copy), "\(signing)")
        }
        // Every Developer ID signature names a team, so a rule without one is for Apple's own software: it needs
        // Apple's signature, and another developer claiming the bundle identifier does not inherit it.
        let teamless = AppRef(name: "Slack", bundleID: "com.example.chat")
        #expect(!teamless.matches(slack))
        copy.signing = CodeSigning(kind: .unsigned)
        #expect(!teamless.matches(copy))
    }

    @Test func anAppleAppsRuleNeedsApplesSignature() {
        let safari = AppIdentity(name: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari",
                                 signing: .apple)
        let rule = safari.ref()
        #expect(rule.teamID == nil && rule.identifyBy == .signature && rule.matches(safari))
        var impostor = safari
        impostor.path = "/Users/me/Downloads/Safari.app/Contents/MacOS/Safari"
        impostor.signing = .developer("Somebody", team: "EVIL123456")
        #expect(!rule.matches(impostor))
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
        #expect(!net.contains(IPAddress("10.0.0.1")!))
        #expect(!CIDR("10.0.0.0/8")!.contains(IPAddress("2001:db8::1")!))
        #expect(IPAddress("::ffff:10.1.2.3") == IPAddress("10.1.2.3"))
    }

    @Test func cidrOfMappedAddressesIsIPv4() throws {
        #expect(CIDR("::ffff:10.0.0.0/104") == CIDR("10.0.0.0/8"))
        #expect(CIDR("::ffff:192.0.2.7/128") == CIDR("192.0.2.7"))
        #expect(CIDR("::ffff:0.0.0.0/96") == CIDR("0.0.0.0/0"))
        #expect(CIDR("::ffff:10.0.0.0/129") == nil && CIDR("::ffff:10.0.0.0/64") == nil && CIDR("10.0.0.0/104") == nil)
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
