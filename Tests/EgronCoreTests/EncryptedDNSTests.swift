import Foundation
import Network
import Testing
@testable import EgronCore

@Suite("Encrypted DNS") struct EncryptedDNSTests {
    private func query(id: UInt16, name: String, type: UInt16 = 1) -> Data {
        var m: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xff), 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]
        for label in name.split(separator: ".") { m.append(UInt8(label.utf8.count)); m += Array(label.utf8) }
        m += [0, UInt8(type >> 8), UInt8(type & 0xff), 0, 1]
        return Data(m)
    }

    private func upstream(_ settings: EncryptedDNSSettings) throws -> DNSUpstream {
        try settings.upstream().get()
    }

    // MARK: - Settings

    @Test func presetsCarryTheirAddressesSoTheServerNameIsNeverLookedUp() throws {
        var s = EncryptedDNSSettings()
        let quad9 = try upstream(s)
        #expect(quad9.url?.absoluteString == "https://dns.quad9.net/dns-query")
        #expect(quad9.addresses.contains("9.9.9.9") && quad9.port == 443)
        s.provider = .cloudflare; s.transport = .tls
        let cloudflare = try upstream(s)
        #expect(cloudflare.host == "one.one.one.one" && cloudflare.path == nil && cloudflare.port == 853 && cloudflare.url == nil)
        s.provider = .google; s.transport = .https
        #expect(try upstream(s).url?.absoluteString == "https://dns.google/dns-query")
    }

    @Test func quicIsOfferedOnlyWhereTheServerServesIt() throws {
        var s = EncryptedDNSSettings()
        s.transport = .quic
        let quad9 = try upstream(s)
        #expect(quad9.host == "dns.quad9.net" && quad9.path == nil && quad9.port == 853 && quad9.url == nil)
        for provider in [EncryptedDNSProvider.cloudflare, .google] {
            s.provider = provider
            #expect(s.upstream() == .failure(.unsupportedTransport))
        }
        s.provider = .nextDNS; s.nextDNSProfile = "abc123"
        #expect(try upstream(s).host == "abc123.dns.nextdns.io")
        s.provider = .custom; s.customAddresses = ["192.0.2.1"]; s.customServerName = "dns.example.com"
        let custom = try upstream(s)
        #expect(custom.transport == .quic && custom.host == "dns.example.com")
        let decoded = try JSONDecoder().decode(DNSUpstream.self, from: JSONEncoder().encode(custom))
        #expect(decoded == custom)
        var withPath = custom; withPath.path = "/dns-query"
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(DNSUpstream.self, from: JSONEncoder().encode(withPath)) }
    }

    @Test func nextDNSNeedsAConfigurationID() throws {
        var s = EncryptedDNSSettings()
        s.provider = .nextDNS
        #expect(s.upstream() == .failure(.invalidNextDNSProfile))
        s.nextDNSProfile = "ab/c"
        #expect(s.upstream() == .failure(.invalidNextDNSProfile))
        s.nextDNSProfile = " ABC123 "
        #expect(try upstream(s).url?.absoluteString == "https://dns.nextdns.io/abc123")
        s.transport = .tls
        #expect(try upstream(s).host == "abc123.dns.nextdns.io")
    }

    @Test func customServersAreValidated() throws {
        var s = EncryptedDNSSettings()
        s.provider = .custom
        s.customURL = "https://dns.example.com/dns-query"
        #expect(s.upstream() == .failure(.invalidAddresses))
        s.customAddresses = ["192.0.2.1", "not an address"]
        #expect(s.upstream() == .failure(.invalidAddresses))
        s.customAddresses = ["192.0.2.1", " 2001:db8::1 "]
        let custom = try upstream(s)
        #expect(custom.host == "dns.example.com" && custom.path == "/dns-query" && custom.addresses == ["192.0.2.1", "2001:db8::1"])
        for bad in ["http://dns.example.com/dns-query", "https://192.0.2.1/dns-query", "https://dns.example.com/q?dns=x",
                    "https://user@dns.example.com/", "https://dns.example.com:8443/", "dns.example.com",
                    "https://dns.example.com/" + String(repeating: "a", count: 300)] {
            s.customURL = bad
            #expect(s.upstream() == .failure(.invalidURL), "\(bad)")
        }
        // Every URL the settings accept, the extension accepts too.
        for good in ["https://dns.example.com/q;a", "https://dns.example.com/a b", "https://dns.example.com"] {
            s.customURL = good
            let accepted = try upstream(s)
            #expect(accepted.url != nil, "\(good)")
            #expect(try JSONDecoder().decode(DNSUpstream.self, from: JSONEncoder().encode(accepted)) == accepted, "\(good)")
        }
        s.customURL = "https://dns.example.com/dns-query"
        s.transport = .tls
        #expect(s.upstream() == .failure(.invalidServerName))
        s.customServerName = "Dns.Example.com."
        #expect(try upstream(s).host == "dns.example.com")
    }

    @Test func settingsDecodeTolerantly() throws {
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"showAlerts":false}"#.utf8))
        #expect(old.encryptedDNS == EncryptedDNSSettings() && !old.encryptedDNS.enabled)
        let later = try JSONDecoder().decode(EncryptedDNSSettings.self, from: Data(#"{"enabled":true,"provider":"dnsOverMoon","fallback":"x"}"#.utf8))
        #expect(later.enabled && later.provider == .quad9 && later.fallback == .failLookups)
        var s = AppSettings()
        s.encryptedDNS.enabled = true
        s.encryptedDNS.customAddresses = ["192.0.2.1"]
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)) == s)
    }

    @Test func profilesSavedBeforeExceptionsStillDecode() throws {
        var p = Profile(name: "Work", dnsExceptions: ["corp.example.com"])
        let data = try JSONEncoder().encode(p)
        #expect(try JSONDecoder().decode(Profile.self, from: data) == p)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["dnsExceptions"] = nil
        p.dnsExceptions = []
        #expect(try JSONDecoder().decode(Profile.self, from: JSONSerialization.data(withJSONObject: object)) == p)
    }

    // MARK: - What the extension accepts

    @Test func theExtensionRejectsAMalformedServer() throws {
        let good = try upstream(EncryptedDNSSettings())
        let data = try JSONEncoder().encode(EncryptedDNSConfiguration(upstream: good, exceptions: ["Corp.Example.com"]))
        let decoded = try JSONDecoder().decode(EncryptedDNSConfiguration.self, from: data)
        #expect(decoded.upstream == good && decoded.exceptions == ["corp.example.com"])
        for bad in [
            #"{"upstream":{"transport":"https","host":"dns.quad9.net","path":"/q","addresses":[]}}"#,
            #"{"upstream":{"transport":"https","host":"9.9.9.9","path":"/q","addresses":["9.9.9.9"]}}"#,
            #"{"upstream":{"transport":"https","host":"dns.quad9.net","addresses":["9.9.9.9"]}}"#,
            #"{"upstream":{"transport":"https","host":"dns.quad9.net","path":"/q?x=1","addresses":["9.9.9.9"]}}"#,
            #"{"upstream":{"transport":"https","host":"dns.quad9.net","path":"/a b","addresses":["9.9.9.9"]}}"#,
            #"{"upstream":{"transport":"https","host":"dns.quad9.net","path":"/%zz","addresses":["9.9.9.9"]}}"#,
            #"{"upstream":{"transport":"https","host":"dns.quad9.net","path":"/%","addresses":["9.9.9.9"]}}"#,
            #"{"upstream":{"transport":"https","host":"dns.quad9.net","path":"/é","addresses":["9.9.9.9"]}}"#,
            #"{"upstream":{"transport":"tls","host":"dns.quad9.net","path":"/q","addresses":["9.9.9.9"]}}"#,
            #"{"upstream":{"transport":"tls","host":"dns quad9","addresses":["9.9.9.9"]}}"#,
            #"{"exceptions":["bad name/"]}"#,
        ] {
            #expect(throws: DecodingError.self, "\(bad)") { try JSONDecoder().decode(EncryptedDNSConfiguration.self, from: Data(bad.utf8)) }
        }
    }

    // MARK: - Routing

    @Test func lookupsGoWhereTheConfigurationSays() throws {
        let server = try upstream(EncryptedDNSSettings())
        let now = Date(timeIntervalSince1970: 1_000)
        var config = EncryptedDNSConfiguration(upstream: server, exceptions: ["corp.example.com"])
        #expect(config.route(for: "www.example.com", at: now) == .encrypted(server))
        #expect(config.route(for: "DNS.Quad9.net.", at: now) == .server(addresses: server.addresses))
        #expect(config.route(for: "corp.example.com", at: now) == .network)
        #expect(config.route(for: "git.corp.example.com", at: now) == .network)
        #expect(config.route(for: "notcorp.example.com", at: now) == .encrypted(server))
        #expect(config.route(for: "printer", at: now) == .network)
        #expect(config.route(for: "nas.home.arpa", at: now) == .network)
        #expect(config.route(for: "1.1.168.192.in-addr.arpa", at: now) == .network)
        #expect(config.route(for: "1.0.20.172.in-addr.arpa", at: now) == .network)
        #expect(config.route(for: "1.0.32.172.in-addr.arpa", at: now) == .encrypted(server))
        config.networkDNSUntil = now.addingTimeInterval(300)
        #expect(config.route(for: "www.example.com", at: now) == .network)
        #expect(config.route(for: "dns.quad9.net", at: now) == .server(addresses: server.addresses))
        #expect(config.route(for: "www.example.com", at: now.addingTimeInterval(300)) == .encrypted(server))
        #expect(EncryptedDNSConfiguration(upstream: nil).route(for: "www.example.com", at: now) == .network)
    }

    // MARK: - Wire format

    @Test func questionsOfAnyTypeAreRead() throws {
        let q = try #require(DNSWire.question(in: query(id: 0x1234, name: "WWW.Example.com", type: 65)))
        #expect(q.id == 0x1234 && q.name == "www.example.com" && q.type == 65 && q.end == 33)
        #expect(DNSWire.question(in: Data([0, 1, 0x81, 0x80, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1])) == nil)
        #expect(DNSWire.question(in: query(id: 1, name: "example.com").prefix(20)) == nil)
    }

    @Test func theProxyAnswersForTheServerItself() throws {
        let a = query(id: 0xbeef, name: "dns.quad9.net")
        let q = try #require(DNSWire.question(in: a))
        let reply = DNSWire.answer(for: a, q, addresses: ["9.9.9.9", "2620:fe::fe", "149.112.112.112"])
        let parsed = try #require(DNSMessage.answers(in: reply))
        #expect(parsed == DNSAnswer(id: 0xbeef, name: "dns.quad9.net", addresses: ["9.9.9.9", "149.112.112.112"]))
        #expect(DNSWire.isResponse(reply, to: q))
        let aaaa = query(id: 7, name: "dns.quad9.net", type: 28)
        let aaaaQuestion = try #require(DNSWire.question(in: aaaa))
        let v6 = try #require(DNSMessage.answers(in: DNSWire.answer(for: aaaa, aaaaQuestion, addresses: ["9.9.9.9", "2620:fe::fe"])))
        #expect(v6.addresses == ["2620:fe::fe"])
        let https = query(id: 8, name: "dns.quad9.net", type: 65)
        let httpsQuestion = try #require(DNSWire.question(in: https))
        let empty = DNSWire.answer(for: https, httpsQuestion, addresses: ["9.9.9.9"])
        #expect(empty[3] & 0x0f == 0 && empty[7] == 0)
    }

    @Test func failuresAreServerFailuresForTheSameQuestion() throws {
        let a = query(id: 42, name: "example.com")
        let q = try #require(DNSWire.question(in: a))
        let reply = DNSWire.failure(for: a, q)
        #expect(DNSWire.id(of: reply) == 42 && reply[2] & 0x80 != 0 && reply[3] & 0x0f == 2)
        #expect(DNSWire.isResponse(reply, to: q))
        #expect(!DNSWire.isResponse(a, to: q))
        #expect(!DNSWire.isResponse(DNSWire.withID(43, reply), to: q))
        let other = try #require(DNSWire.question(in: query(id: 42, name: "example.org")))
        #expect(!DNSWire.isResponse(reply, to: other))
    }

    @Test func streamsSplitIntoMessagesAcrossReads() {
        let one = query(id: 1, name: "a.example"), two = query(id: 2, name: "b.example")
        var stream = DNSWire.framed(one) + DNSWire.framed(two)
        var framer = DNSStreamFramer()
        #expect(framer.append(stream.prefix(5)).isEmpty)
        stream = stream.dropFirst(5)
        #expect(framer.append(stream.prefix(DNSWire.framed(one).count - 5 + 3)) == [one])
        #expect(framer.append(Data(stream.dropFirst(DNSWire.framed(one).count - 5 + 3))) == [two])
        #expect(framer.append(Data()).isEmpty)
    }

    @Test func dnsOverHTTPSFollowsRFC8484() throws {
        let url = try #require(URL(string: "https://dns.quad9.net/dns-query"))
        let request = DNSOverHTTPS.request(query(id: 0x5555, name: "example.com"), to: url, timeout: 5)
        #expect(request.httpMethod == "POST" && request.url == url)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/dns-message")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/dns-message")
        #expect(request.httpBody.flatMap(DNSWire.id(of:)) == 0)

        let sent = query(id: 0x5555, name: "example.com")
        let body = DNSWire.withID(0, DNSWire.failure(for: sent, try #require(DNSWire.question(in: sent))))
        func response(_ status: Int, _ type: String) -> HTTPURLResponse? {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/2", headerFields: ["Content-Type": type])
        }
        let ok = try DNSOverHTTPS.response(body, response(200, "application/dns-message; charset=x"), id: 0x5555).get()
        #expect(DNSWire.id(of: ok) == 0x5555)
        #expect(DNSOverHTTPS.response(body, response(503, "application/dns-message"), id: 1) == .failure(.httpStatus(503)))
        #expect(DNSOverHTTPS.response(body, response(200, "text/html"), id: 1) == .failure(.badResponse))
        #expect(DNSOverHTTPS.response(Data([1, 2]), response(200, "application/dns-message"), id: 1) == .failure(.badResponse))
        #expect(DNSOverHTTPS.response(body, nil, id: 1) == .failure(.badResponse))
    }

    @Test func aServerThatStopsAnsweringIsNotWaitedForUntilItAnswersAgain() {
        let now = Date(timeIntervalSince1970: 1_000)
        var outage = EncryptedDNSOutage()
        #expect(!outage.isDown(at: now))
        for error in [DNSUpstreamError.httpStatus(500), .badResponse, .stopped, .busy] { outage.record(.failure(error), at: now) }
        #expect(!outage.isDown(at: now))
        outage.record(.failure(.timedOut), at: now)
        #expect(outage.isDown(at: now.addingTimeInterval(29)) && !outage.isDown(at: now.addingTimeInterval(31)))
        let first = outage.startProbe(), second = outage.startProbe()
        #expect(first && !second)
        outage.endProbe(.failure(.unreachable("x")), at: now.addingTimeInterval(10))
        #expect(outage.isDown(at: now.addingTimeInterval(35)))
        let third = outage.startProbe()
        #expect(third)
        outage.endProbe(.success(Data()), at: now.addingTimeInterval(11))
        #expect(!outage.isDown(at: now.addingTimeInterval(12)))
    }

    @Test func connectionErrorsReadPlainly() {
        #expect(DNSUpstreamError(.posix(.ETIMEDOUT)) == .timedOut)
        #expect(DNSUpstreamError(.posix(.ECONNREFUSED)).description == "The server refused the connection")
        #expect(DNSUpstreamError(.posix(.EHOSTUNREACH)).description == "The server could not be reached")
        #expect(DNSUpstreamError(.tls(errSSLBadCert)).description == "The server’s secure connection could not be verified")
        for error in [NWError.posix(.ECONNRESET), .posix(.ENETDOWN), .dns(-65554), .posix(.EPERM)] {
            #expect(!DNSUpstreamError(error).description.contains("NWError"))
        }
        #expect(DNSUpstreamError(URLError(.timedOut)) == .timedOut)
        #expect(DNSUpstreamError(URLError(.serverCertificateUntrusted)) == DNSUpstreamError(.tls(errSSLBadCert)))
        #expect(DNSUpstreamError(URLError(.cannotFindHost)).description == "The server could not be reached")
    }

    // MARK: - Evidence

    @Test func answersCountForEveryoneOnlyFromTheChosenServerOrTheSystemResolver() {
        let resolver = AppIdentity(name: "mDNSResponder", path: "/usr/sbin/mDNSResponder", signing: CodeSigning(kind: .appleSystem))
        let impostor = AppIdentity(name: "mDNSResponder", path: "/usr/sbin/mDNSResponder", signing: CodeSigning(kind: .adHoc))
        let app = AppIdentity(name: "node", path: "/opt/homebrew/bin/node", signing: CodeSigning(kind: .adHoc))
        #expect(DNSEvidence.scope(fromEncryptedServer: true, app: app) == .some(nil))
        #expect(DNSEvidence.scope(fromEncryptedServer: true, app: nil) == .some(nil))
        #expect(DNSEvidence.scope(fromEncryptedServer: false, app: resolver) == .some(nil))
        #expect(DNSEvidence.scope(fromEncryptedServer: false, app: impostor) == .some(impostor.id))
        #expect(DNSEvidence.scope(fromEncryptedServer: false, app: app) == .some(app.id))
        #expect(DNSEvidence.scope(fromEncryptedServer: false, app: nil) == nil)
    }

    @Test func onlyTheReplyToTheQuestionIsRecorded() throws {
        let sent = query(id: 9, name: "dns.quad9.net")
        let q = try #require(DNSWire.question(in: sent))
        let reply = DNSWire.answer(for: sent, q, addresses: ["9.9.9.9"])
        #expect(DNSEvidence.answer(in: reply, to: q)?.addresses == ["9.9.9.9"])
        #expect(DNSEvidence.answer(in: reply, to: nil) == nil)
        #expect(DNSEvidence.answer(in: DNSWire.withID(10, reply), to: q) == nil)
        let other = try #require(DNSWire.question(in: query(id: 9, name: "evil.example")))
        #expect(DNSEvidence.answer(in: reply, to: other) == nil)
        #expect(DNSEvidence.answer(in: DNSWire.failure(for: sent, q), to: q) == nil)
    }

    // MARK: - UDP size

    @Test func answersTooLargeForUDPAreMarkedTruncated() throws {
        let plain = query(id: 3, name: "big.example")
        let q = try #require(DNSWire.question(in: plain))
        #expect(DNSWire.udpLimit(of: plain, q) == 512)
        var edns = [UInt8](plain)
        edns[11] = 1
        edns += [0, 0, 41, 0x10, 0x00, 0, 0, 0, 0, 0, 0]
        let withEDNS = Data(edns)
        let ednsQuestion = try #require(DNSWire.question(in: withEDNS))
        #expect(DNSWire.udpLimit(of: withEDNS, ednsQuestion) == 4096)

        let addresses = (1...60).map { "198.51.100.\($0)" }
        let big = DNSWire.answer(for: plain, q, addresses: addresses)
        #expect(big.count > 512)
        let cut = DNSWire.fittingUDP(big, query: plain, q)
        #expect(cut[2] & 0x02 != 0 && cut[7] == 0 && DNSWire.isResponse(cut, to: q) && cut.count < 512)
        #expect(DNSWire.fittingUDP(big, query: withEDNS, ednsQuestion) == big)
        let small = DNSWire.answer(for: plain, q, addresses: ["198.51.100.1"])
        #expect(DNSWire.fittingUDP(small, query: plain, q) == small)
    }
}
