import Foundation

public struct LittleSnitchExport: Sendable {
    public let data: Data
    public let skipped: [String]
    public let count: Int

    public init(rules: [Rule], groups: [RuleGroup]) throws {
        let disabled = Set(groups.filter { !$0.isEnabled }.map(\.id))
        var rows: [[String: Any]] = []
        var omissions: [String] = []
        for rule in rules {
            let c = rule.condition
            func skip(_ reason: String) { omissions.append("\(rule.displayName()): \(reason)") }
            guard rule.lifetime == .forever, rule.schedule == nil else { skip("Time-limited rule"); continue }
            guard c.interface == .any else { skip("Network interface condition"); continue }
            guard c.direction != .both else { skip("Both directions in one rule"); continue }
            guard RuleValidator.validate(rule).isEmpty else { skip("Invalid condition"); continue }
            var row: [String: Any] = ["action": rule.action.rawValue, "direction": c.direction.rawValue,
                                      "disabled": !rule.isEnabled || disabled.contains(rule.groupID),
                                      "priority": rule.isPriority ? "high" : "regular", "notes": rule.notes]
            switch c.app {
            case .any: row["process"] = "any"
            case .app(let ref):
                if ref.identifyBy == .signature, let id = ref.bundleID, let team = ref.teamID,
                   !id.isEmpty, !team.isEmpty, !id.contains("/"), !team.contains("/") {
                    row["process"] = "identifier.\(team)/\(id)"
                } else if ref.identifyBy == .path, ref.isUnpinned, let path = ref.path, path.hasPrefix("/") {
                    row["process"] = path
                } else { skip("Pinned build or signature without a team"); continue }
            case .group, .appleServices: skip("Application group or Apple services"); continue
            }
            switch c.server {
            case .any: row["remote"] = "any"
            case .host(let host): row["remote-hosts"] = host
            case .domain(let domain): row["remote-domains"] = domain
            case .cidr(let range): row["remote-addresses"] = range.description
            case .country: skip("Country condition"); continue
            case .appleDomains: skip("Apple domains"); continue
            }
            if c.port != .any { row["ports"] = c.port.title }
            if c.transport != .any { row["protocol"] = c.transport.rawValue }
            rows.append(row)
        }
        count = rows.count
        skipped = omissions
        data = try JSONSerialization.data(withJSONObject: ["name": "Egron Rules", "description": "", "rules": rows],
                                          options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
    }
}
