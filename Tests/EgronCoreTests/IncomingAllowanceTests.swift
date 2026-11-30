import Foundation
import Testing
@testable import EgronCore

@Suite("Incoming from the local network") struct IncomingLocalNetworkTests {
    typealias F = Fx

    static let mDNSResponder = AppIdentity(name: "mDNSResponder", path: "/usr/sbin/mDNSResponder", signing: .apple)
    static let denyIncoming = Profile(name: "Cafe", incomingDefault: .deny, enabledGroupIDs: [F.group.id])

    static func incoming(_ app: AppIdentity = F.node, from ip: String, port: UInt16 = 3000, transport: TransportProtocol = .tcp,
                         onLocalSubnet: Bool = false) -> ConnectionRequest {
        ConnectionRequest(app: app, host: nil, ip: ip, port: port, transport: transport, direction: .incoming, onLocalSubnet: onLocalSubnet)
    }

    static func engine(_ rules: [Rule] = [], allowLocal: Bool = true) -> RuleEngine {
        RuleEngine(rules: rules, groups: [F.group], profile: denyIncoming, mode: .silentDeny, allowIncomingFromLocalNetwork: allowLocal)
    }

    @Test func anyProgramMayReceiveFromTheLocalNetwork() {
        for ip in ["172.20.10.1", "192.168.1.20", "10.128.40.1", "169.254.3.4", "127.0.0.1", "::1", "fe80::1", "fd00::5",
                   "224.0.0.251", "ff02::fb", "255.255.255.255"] {
            let v = Self.engine().evaluate(Self.incoming(from: ip))
            #expect(v.action == .allow, "\(ip)")
            #expect(v.source == .localNetworkIncoming, "\(ip)")
        }
    }

    @Test func publicSendersFallBackToTheProfileDefault() {
        for ip in ["203.0.113.9", "100.64.0.1", "2405:4802:33:b330::5", "17.253.85.134"] {
            let v = Self.engine().evaluate(Self.incoming(Self.mDNSResponder, from: ip, port: 5353, transport: .udp))
            #expect(v.action == .deny, "\(ip)")
            #expect(v.source == .incomingDefault, "\(ip)")
        }
    }

    @Test func aGlobalIPv6NeighbourOnOurOwnSubnetIsLocal() {
        let neighbour = Self.incoming(Self.mDNSResponder, from: "2405:4802:33:b330::5", port: 5353, transport: .udp, onLocalSubnet: true)
        #expect(Self.engine().evaluate(neighbour).action == .allow)
        let endpoint = Endpoint(host: nil, ip: "2405:4802:33:b330::5", port: 5353, transport: .udp, onLocalSubnet: true)
        #expect(ConnectionRequest(app: Self.mDNSResponder, endpoint: endpoint, direction: .incoming).isFromLocalNetwork)
    }

    @Test func switchingItOffUsesTheProfileDefault() {
        let v = Self.engine(allowLocal: false).evaluate(Self.incoming(from: "192.168.1.20"))
        #expect(v.action == .deny)
        #expect(v.source == .incomingDefault)
    }

    @Test func userRulesComeFirst() {
        let block = F.rule(.deny, app: .app(F.node.ref()), direction: .incoming)
        #expect(Self.engine([block]).evaluate(Self.incoming(from: "192.168.1.20")).action == .deny)
    }

    @Test func outgoingConnectionsAreNotAffected() {
        let out = ConnectionRequest(app: F.node, host: nil, ip: "192.168.1.20", port: 3000, transport: .tcp, direction: .outgoing)
        #expect(Self.engine().evaluate(out).action == .deny)
    }

    @Test func olderSavedConfigurationsAllowTheLocalNetwork() throws {
        var json = try JSONSerialization.jsonObject(with: FilterIPC.encode(FilterConfiguration(mode: .silentDeny))!) as! [String: Any]
        #expect(json["allowIncomingFromLocalNetwork"] as? Bool == true)
        json["allowIncomingFromLocalNetwork"] = nil
        let decoded = try #require(FilterIPC.decode(FilterConfiguration.self, from: try JSONSerialization.data(withJSONObject: json)))
        #expect(decoded.allowIncomingFromLocalNetwork)
        #expect(decoded.mode == .silentDeny)
        let off = FilterConfiguration(allowIncomingFromLocalNetwork: false)
        #expect(FilterIPC.decode(FilterConfiguration.self, from: FilterIPC.encode(off)!)?.allowIncomingFromLocalNetwork == false)
    }

    @Test func olderSettingsAndConnectionsDecode() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"showAlerts":false}"#.utf8))
        #expect(settings.allowIncomingFromLocalNetwork)
        let endpoint = try JSONDecoder().decode(Endpoint.self, from: Data(#"{"ip":"1.2.3.4","port":5,"transport":"udp"}"#.utf8))
        #expect(endpoint.onLocalSubnet == nil)
    }
}

@Suite("Local subnets") struct LocalSubnetTests {
    @Test func netmaskPrefixLengths() {
        #expect(InterfaceResolver.prefixLength(ofMask: [255, 255, 255, 240]) == 28)
        #expect(InterfaceResolver.prefixLength(ofMask: [255, 255, 0, 0]) == 16)
        #expect(InterfaceResolver.prefixLength(ofMask: [0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff] + [UInt8](repeating: 0, count: 8)) == 64)
        #expect(InterfaceResolver.prefixLength(ofMask: [255, 0, 255, 0]) == nil)
    }

    @Test func tunnelsAndLoopbackAreNotLocalSubnets() {
        #expect(InterfaceResolver.isTunnelOrLoopback("utun4"))
        #expect(InterfaceResolver.isTunnelOrLoopback("lo0"))
        #expect(!InterfaceResolver.isTunnelOrLoopback("en0"))
        #expect(!InterfaceResolver.isTunnelOrLoopback("bridge100"))
    }

    @Test func documentationAddressesAreNeverOnASubnet() {
        let resolver = InterfaceResolver()
        #expect(!resolver.isOnLocalSubnet("203.0.113.9"))
        #expect(!resolver.isOnLocalSubnet("2001:db8::1"))
    }
}
