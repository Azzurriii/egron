import Foundation
import Testing
@testable import EgronCore

@Suite("Network input handling") struct NetworkInputTests {
    private func dnsMessage(id: UInt16, name: String, flags: [UInt8], answers: [[UInt8]] = []) -> Data {
        var m: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xff)] + flags + [0, 1, 0, UInt8(answers.count), 0, 0, 0, 0]
        for label in name.split(separator: ".") { m.append(UInt8(label.utf8.count)); m += Array(label.utf8) }
        m += [0, 0, 1, 0, 1]
        for address in answers { m += [0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 60, 0, UInt8(address.count)] + address }
        return Data(m)
    }

    @Test func cidrClearsHostBits() throws {
        let range = try #require(CIDR("10.0.0.5/8"))
        #expect(range.description == "10.0.0.0/8")
        #expect(range == CIDR("10.0.0.0/8"))
        #expect(CIDR("192.168.1.130/25")?.description == "192.168.1.128/25")
        #expect(CIDR("2001:db8::1/32")?.description == "2001:db8::/32")
        #expect(CIDR("203.0.113.9")?.description == "203.0.113.9")
        #expect(BlocklistEntry("10.1.2.3/16")?.value == "10.1.0.0/16")
    }

    @Test func queriesAndAnswersCarryTheirTransactionID() throws {
        let query = try #require(DNSMessage.query(in: dnsMessage(id: 0xbeef, name: "Api.Example.com", flags: [0x01, 0x00])))
        #expect(query == DNSQuery(id: 0xbeef, name: "api.example.com"))
        let answer = try #require(DNSMessage.answers(in: dnsMessage(id: 0xbeef, name: "api.example.com", flags: [0x81, 0x80],
                                                                     answers: [[203, 0, 113, 7]])))
        #expect(answer.id == 0xbeef && answer.name == "api.example.com" && answer.addresses == ["203.0.113.7"])
        #expect(DNSMessage.query(in: dnsMessage(id: 1, name: "a.example", flags: [0x81, 0x80], answers: [[1, 2, 3, 4]])) == nil)
        #expect(DNSMessage.query(in: Data([0, 1, 1, 0])) == nil)
    }

    @Test func namesLearnedByOneProcessStayWithIt() {
        var cache = HostNameCache(capacity: 64, lifetime: 100)
        let t0 = Date(timeIntervalSince1970: 1_000)
        cache.record(name: "api.github.com", addresses: ["203.0.113.9"], at: t0, scope: "com.example.malware")
        #expect(cache.name(for: "203.0.113.9", at: t0, scope: "com.example.malware") == "api.github.com")
        #expect(cache.name(for: "203.0.113.9", at: t0, scope: "com.apple.Safari") == nil)
        #expect(cache.name(for: "203.0.113.9", at: t0) == nil)

        cache.record(name: "example.com", addresses: ["198.51.100.1"], at: t0)
        #expect(cache.name(for: "198.51.100.1", at: t0, scope: "com.apple.Safari") == "example.com")
        cache.record(name: "own.example", addresses: ["198.51.100.1"], at: t0.addingTimeInterval(1), scope: "tool")
        #expect(cache.name(for: "198.51.100.1", at: t0.addingTimeInterval(2), scope: "tool") == "own.example")
        #expect(cache.name(for: "198.51.100.1", at: t0.addingTimeInterval(2), scope: "other") == "example.com")
    }

    @Test func routeLookupFindsTheOutgoingInterface() {
        #expect(InterfaceResolver.routedInterfaceName(to: IPAddress("127.0.0.1")!)?.hasPrefix("lo") == true)
        #expect(InterfaceResolver().interface(routingTo: "127.0.0.1")?.kind == .loopback)
        #expect(InterfaceResolver().interface(routingTo: "not an address") == nil)
    }
}
