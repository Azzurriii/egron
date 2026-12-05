import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor
@Suite("Scanners") struct ScannerModelTests {
    private func model() throws -> AppModel {
        let m = AppModel(store: try Store(location: .memory), evaluator: CachedRuleEvaluator())
        m.bootstrapDefaults()
        m.infrastructureAddresses = { ["192.168.1.1"] }
        return m
    }

    private func scan(_ ip: String) -> ThreatPattern {
        var p = ThreatPattern(kind: .portScan, entity: ip, detail: "4 ports", firstSeen: Date(), lastSeen: Date(), occurrences: 4)
        p.isInbound = true
        return p
    }

    @Test func aDetectedScannerIsListedWithoutBlocking() throws {
        let m = try model()
        m.listScanners([scan("192.168.1.50")])
        let rule = try #require(m.scannerRule(for: "192.168.1.50"))
        #expect(!rule.isEnabled && rule.action == .deny && rule.condition.direction == .both)
        #expect(m.profiles.allSatisfy { $0.enabledGroupIDs.contains(Scanners.groupID) })
    }

    @Test func automaticBlockingIsTemporaryAndSparesTheRouter() throws {
        let m = try model()
        let patterns = [scan("192.168.1.50"), scan("192.168.1.1")]
        m.listScanners(patterns)
        m.blockScanners(patterns, policy: AutoBlockPolicy(enabled: true, ttlSeconds: 900), now: Date())
        let rule = try #require(m.scannerRule(for: "192.168.1.50"))
        #expect(rule.isEnabled)
        if case .until = rule.lifetime {} else { Issue.record("an automatic block must expire") }
        #expect(m.scannerRule(for: "192.168.1.1") == nil)
    }

    @Test func neverBlockSurvivesTheNextDetection() throws {
        let m = try model()
        m.blockAddress("203.0.113.7", for: nil)
        let rule = try #require(m.scannerRule(for: "203.0.113.7"))
        #expect(rule.isEnabled && rule.lifetime == .forever)
        m.setScannerBlock(rule.id, .never)
        m.blockScanners([scan("203.0.113.7")], policy: AutoBlockPolicy(enabled: true), now: Date())
        #expect(m.scannerRule(for: "203.0.113.7")?.isEnabled == false)
        #expect(m.rules.filter { $0.groupID == Scanners.groupID }.count == 1)
    }

    @Test func probingSeveralLocalServicesIsAScanEvenFromTheLocalNetwork() {
        var engine = PatternEngine()
        let now = Date()
        let found = [22, 445, 548, 5900].flatMap { port in
            engine.observe(PatternFeed(ip: "192.168.1.50", servicePort: UInt16(port), bytes: 0, direction: .incoming,
                                       timestamp: now, isLocalPeer: true))
        }
        #expect(found.map(\.kind) == [.portScan] && found.first?.isInbound == true)
    }
}
