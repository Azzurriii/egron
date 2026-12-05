import Foundation
import SystemConfiguration
import EgronCore

/// Addresses that probed this Mac are ordinary deny rules in one group, so the list is edited like any other
/// rules and the filter ends a temporary block itself. A rule turned off lists an address without blocking it,
/// and keeps it from being blocked automatically.
public enum Scanners {
    public static let groupID = UUID(uuidString: "00000000-0000-0000-0000-5ca77e250001")!
    public static let groupName = "Scanners"
}

public enum ScannerBlock: Sendable, Equatable {
    case temporary(TimeInterval), permanent, never
}

enum NetworkInfrastructure {
    static func addresses() -> Set<String> {
        func values(_ key: String) -> [String: Any] {
            SCDynamicStoreCopyValue(nil, key as CFString) as? [String: Any] ?? [:]
        }
        let routers = ["IPv4", "IPv6"].compactMap { values("State:/Network/Global/\($0)")["Router"] as? String }
        let resolvers = values("State:/Network/Global/DNS")["ServerAddresses"] as? [String] ?? []
        return Set((routers + resolvers).compactMap { IPAddress(String($0.prefix { $0 != "%" }))?.description })
    }
}

extension AppModel {
    /// Notes new scanners, turned off: nothing is blocked until the user or automatic blocking turns one on.
    func listScanners(_ patterns: [ThreatPattern]) {
        for pattern in patterns where scannerRule(for: pattern.entity) == nil && !isNeverBlockedAutomatically(pattern.entity) {
            addScannerRule(pattern.entity, notes: pattern.detail, isEnabled: false, lifetime: .forever)
        }
    }

    /// With automatic blocking on, blocks scanners whose evidence is fresh; a repeat offender is blocked longer.
    func blockScanners(_ patterns: [ThreatPattern], policy: AutoBlockPolicy, now: Date) {
        guard policy.enabled else { return }
        for pattern in patterns where !isNeverBlockedAutomatically(pattern.entity) {
            let tier = max(1, offenseLedger.tier(kind: pattern.kind.rawValue, entity: pattern.entity, at: now))
            let until = RuleLifetime.until(now.addingTimeInterval(offenseLedger.ttl(baseTtl: policy.ttlSeconds, tier: tier)))
            guard var rule = scannerRule(for: pattern.entity) else {
                addScannerRule(pattern.entity, notes: pattern.detail, isEnabled: true, lifetime: until)
                continue
            }
            // A block that ran out is renewed. A rule the user turned off stays off.
            if rule.isEnabled, rule.lifetime.isExpired(at: now) {
                rule.lifetime = until
                updateRule(rule)
            } else if !rule.isEnabled, rule.notes == pattern.detail, rule.modifiedAt == nil {
                // Listed by this same pass, before blocking.
                rule.isEnabled = true
                rule.lifetime = until
                updateRule(rule)
            }
        }
    }

    /// The user blocks an address, for `duration` seconds or for good.
    public func blockAddress(_ address: String, for duration: TimeInterval?) {
        let block: ScannerBlock = duration.map { .temporary($0) } ?? .permanent
        if let rule = scannerRule(for: address) { return setScannerBlock(rule.id, block) }
        addScannerRule(address, notes: "Blocked by you", isEnabled: true,
                       lifetime: duration.map { .until(clock().addingTimeInterval($0)) } ?? .forever)
    }

    public func setScannerBlock(_ ruleID: UUID, _ block: ScannerBlock) {
        guard var rule = rule(id: ruleID) else { return }
        rule.isEnabled = block != .never
        if case .temporary(let duration) = block {
            rule.lifetime = .until(clock().addingTimeInterval(duration))
        } else {
            rule.lifetime = .forever
        }
        updateRule(rule)
    }

    func scannerRule(for address: String) -> Rule? {
        guard let range = CIDR(address) else { return nil }
        return rules.first { $0.groupID == Scanners.groupID && $0.condition.server == .cidr(range) }
    }

    /// This Mac itself, multicast, the routers and DNS servers in use and well known resolvers.
    private func isNeverBlockedAutomatically(_ address: String) -> Bool {
        guard let ip = IPAddress(address) else { return true }
        return ip.isLoopback || ip.isMulticast || ip.isBroadcast || AttackPatternGuard.isWellKnownService(address)
            || infrastructureAddresses().contains(ip.description)
    }

    private func addScannerRule(_ address: String, notes: String, isEnabled: Bool, lifetime: RuleLifetime) {
        guard let range = CIDR(address) else { return }
        ensureScannersGroup()
        addRule(Rule(name: "Scanner \(address)", notes: notes, action: .deny,
                     condition: RuleCondition(server: .cidr(range), direction: .both),
                     isEnabled: isEnabled, createdAt: clock(), lifetime: lifetime, groupID: Scanners.groupID))
    }

    /// Created turned on in every profile; a profile where the user later turns it off keeps that choice.
    private func ensureScannersGroup() {
        guard group(id: Scanners.groupID) == nil else { return }
        let g = RuleGroup(id: Scanners.groupID, name: Scanners.groupName, color: .orange,
                          sortOrder: (groups.map(\.sortOrder).max() ?? -1) + 1)
        groups.append(g)
        persist(.groups([g]))
        for i in profiles.indices where profiles[i].enabledGroupIDs.insert(g.id).inserted { persist(.profiles([profiles[i]])) }
    }
}
