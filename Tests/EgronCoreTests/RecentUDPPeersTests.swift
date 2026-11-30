import Foundation
import Testing
@testable import EgronCore

@Suite("Recent UDP peers") struct RecentUDPPeersTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aDatagramFromAServerTheProcessSentToIsAReply() {
        var peers = RecentUDPPeers()
        peers.recordSent(pid: 42, ip: "2404:6800:4005:806::200e", port: 443, at: Self.t0)
        #expect(peers.isReply(pid: 42, from: "2404:6800:4005:806::200e", port: 443, at: Self.t0))
        #expect(peers.isReply(pid: 42, from: "2404:6800:4005:806:0:0:0:200e", port: 443, at: Self.t0.addingTimeInterval(60)),
                "the same address in another spelling")
    }

    @Test func otherProcessesPortsAndAddressesAreNotReplies() {
        var peers = RecentUDPPeers()
        peers.recordSent(pid: 42, ip: "162.159.197.2", port: 443, at: Self.t0)
        #expect(!peers.isReply(pid: 43, from: "162.159.197.2", port: 443, at: Self.t0))
        #expect(!peers.isReply(pid: 42, from: "162.159.197.2", port: 4500, at: Self.t0))
        #expect(!peers.isReply(pid: 42, from: "162.159.197.3", port: 443, at: Self.t0))
        #expect(!peers.isReply(pid: 42, from: "not an address", port: 443, at: Self.t0))
    }

    @Test func repliesExpireAfterTheLifetimeUnlessTrafficContinues() {
        var peers = RecentUDPPeers(lifetime: 300)
        peers.recordSent(pid: 42, ip: "162.159.197.2", port: 443, at: Self.t0)
        #expect(peers.isReply(pid: 42, from: "162.159.197.2", port: 443, at: Self.t0.addingTimeInterval(300)))
        #expect(!peers.isReply(pid: 42, from: "162.159.197.2", port: 443, at: Self.t0.addingTimeInterval(301)))
        peers.recordSent(pid: 42, ip: "162.159.197.2", port: 443, at: Self.t0.addingTimeInterval(250))
        #expect(peers.isReply(pid: 42, from: "162.159.197.2", port: 443, at: Self.t0.addingTimeInterval(500)))
        peers.prune(at: Self.t0.addingTimeInterval(1000))
        #expect(peers.count == 0)
    }

    @Test func capacityForgetsTheOldestPeerFirst() {
        var peers = RecentUDPPeers(lifetime: 3600, capacity: 2)
        peers.recordSent(pid: 1, ip: "10.0.0.1", port: 443, at: Self.t0)
        peers.recordSent(pid: 1, ip: "10.0.0.2", port: 443, at: Self.t0.addingTimeInterval(1))
        peers.recordSent(pid: 1, ip: "10.0.0.3", port: 443, at: Self.t0.addingTimeInterval(2))
        #expect(peers.count == 2)
        #expect(!peers.isReply(pid: 1, from: "10.0.0.1", port: 443, at: Self.t0.addingTimeInterval(3)))
        #expect(peers.isReply(pid: 1, from: "10.0.0.3", port: 443, at: Self.t0.addingTimeInterval(3)))
    }
}
