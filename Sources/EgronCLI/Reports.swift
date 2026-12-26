import EgronCore
import Foundation

private struct Decision: Encodable {
    let action: RuleAction
    let source: String
    let reason: String
    var id: UUID?
    var entry: String?

    init(_ verdict: Verdict) {
        action = verdict.action
        reason = verdict.reason
        switch verdict.source {
        case .rule(let rule): source = "rule"; id = rule
        case .blocklist(let list, let value): source = "blocklist"; id = list; entry = value
        case .modeDefault: source = "modeDefault"
        case .incomingDefault: source = "incomingDefault"
        case .localNetworkIncoming: source = "localNetworkIncoming"
        case .oneTimeDecision: source = "oneTimeDecision"
        case .filterDisabled: source = "filterDisabled"
        case .systemEssential: source = "systemEssential"
        case .lockdown: source = "lockdown"
        case .paused: source = "paused"
        }
    }

    var text: String {
        let reference = id.map { " \($0)" } ?? ""
        return "\(action.rawValue) (\(source)\(reference))  \(clean(reason))"
    }
}

/// The country database of the app this tool is part of; `nil` for a build outside it.
private let countryLookup: CountryLookup? = {
    guard let tool = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
    let url = tool.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/\(CountryDatabase.fileName)")
    return (try? CountryDatabase(url: url))?.country
}()

extension Output {
    @MainActor
    static func policy(_ command: Command, saved: StoredConfiguration, json: Bool, now: Date) throws -> Output {
        let config = saved.configuration
        switch command {
        case .status:
            struct Status: Encodable {
                let liveFilterState = "unknown"
                let filterEnabled, paused, lockdown: Bool
                let mode: OperatingMode
                let activeProfile: String?
                let ruleCount, blocklistCount: Int
            }
            let status = Status(filterEnabled: config.filterEnabled, paused: config.pause != nil, lockdown: config.lockdown, mode: config.mode,
                                activeProfile: config.profile?.name, ruleCount: config.rules.count,
                                blocklistCount: config.blocklists.count)
            let state = status.lockdown ? "Lockdown" : status.filterEnabled ? (status.paused ? "paused" : "on") : "off"
            return try render(status, json: json, text: """
            Saved filter setting  \(state)
            Live filter state     unknown
            Mode                  \(status.mode.title)
            Active profile        \(clean(status.activeProfile ?? "none"))
            Rules                 \(status.ruleCount)
            Blocklists            \(status.blocklistCount)
            """)
        case .explain(let probe):
            let identity = try AppLookup.resolve(probe.app, recorded: saved.apps)
            let request = ConnectionRequest(app: identity.app, host: probe.host, ip: probe.address,
                                            port: probe.port, transport: probe.transport, direction: probe.direction)
            let result = RuleEngine(config, countryOf: countryLookup).explain(request, now: now)
            struct Explanation: Encodable {
                let liveFilterState = "unknown"
                let identitySource: String
                let executable: String
                let destination: String
                let port: UInt16
                let transport: TransportProtocol
                let direction: TrafficDirection
                let interface: NetworkInterface
                let verdict: Decision
                let next: Decision?
                let note: String
            }
            var note = "Saved policy only. Live enforcement, process identity and DNS evidence are unknown. An ask needs a connected app."
            if config.rules.contains(where: { $0.lifetime == .untilQuit || $0.lifetime == .untilLogout || $0.lifetime == .untilRestart }) {
                note += " Session rules may still be awaiting cleanup."
            }
            if config.rules.contains(where: { if case .country = $0.condition.server { $0.isEnabled } else { false } }) {
                if countryLookup == nil { note += " Country rules were not checked: the country database is missing." }
                else if probe.address == nil { note += " Country rules were not checked: they need --address." }
            }
            let report = Explanation(identitySource: identity.origin, executable: identity.app.path,
                                     destination: request.host ?? request.ip ?? "", port: request.port,
                                     transport: request.transport, direction: request.direction, interface: request.interface,
                                     verdict: Decision(result.verdict), next: result.next.map(Decision.init),
                                     note: note)
            return try render(report, json: json, text: """
            \(clean(report.executable)) (\(identity.origin)), \(report.direction.rawValue) \(report.transport.title) \(report.destination) port \(report.port), assumed \(report.interface.displayName)
            Verdict  \(report.verdict.text)
            Next     \(report.next?.text ?? "none")
            \(report.note)
            """)
        case .rules:
            struct Summary: Encodable {
                let id, groupID: UUID
                let enabled, priority: Bool
                let action: RuleAction
                let title: String
                let condition: RuleCondition
            }
            let items = config.rules.map {
                Summary(id: $0.id, groupID: $0.groupID, enabled: $0.isEnabled, priority: $0.isPriority,
                        action: $0.action, title: $0.displayName(appGroups: config.appGroups), condition: $0.condition)
            }
            return try render(items, json: json, text: items.map {
                "\($0.id)  \($0.enabled ? "on " : "off")  \($0.priority ? "priority " : "")\(clean($0.title))"
            }.joined(separator: "\n"))
        case .exportRules:
            let data = try RulesArchive.export(groups: config.groups, rules: config.rules, appGroups: config.appGroups)
            return Output(data: data + Data([10]))
        case .profiles:
            struct ProfileRow: Encodable {
                let id: UUID
                let name: String
                let mode: OperatingMode
                let active: Bool
            }
            let items = saved.profiles.map { ProfileRow(id: $0.id, name: $0.name, mode: $0.mode, active: config.profile?.id == $0.id) }
            return try render(items, json: json, text: items.map {
                "\($0.active ? "*" : " ") \($0.id)  \(clean($0.name))  \($0.mode.title)"
            }.joined(separator: "\n"))
        case .blocklists:
            struct ListRow: Encodable {
                let id: UUID
                let name: String
                let enabled, inProfile: Bool
                let entries: Int
            }
            let items = config.blocklists.map {
                ListRow(id: $0.id, name: $0.name, enabled: $0.isEnabled,
                        inProfile: config.profile?.enabledBlocklistIDs.contains($0.id) ?? true, entries: $0.entries.count)
            }
            return try render(items, json: json, text: items.map {
                "\($0.id)  \($0.enabled ? "on " : "off")  \(clean($0.name))  \($0.entries) entries\($0.inProfile ? "" : " (outside profile)")"
            }.joined(separator: "\n"))
        default: throw CommandError("Expected a saved policy command.")
        }
    }

    static func history(_ rows: [Connection], format: HistoryFormat?, json: Bool) throws -> Output {
        guard let format else {
            struct HistoryRow: Encodable {
                let lastSeen: Date
                let app, destination: String
                let port: UInt16
                let transport: TransportProtocol
                let direction: TrafficDirection
                let action: RuleAction
            }
            let items = rows.map {
                HistoryRow(lastSeen: $0.lastSeen, app: $0.app.name, destination: $0.endpoint.displayHost,
                           port: $0.endpoint.port, transport: $0.endpoint.transport, direction: $0.direction, action: $0.verdict.action)
            }
            return try render(items, json: json, text: items.map {
                "\($0.lastSeen.formatted(.iso8601))  \(clean($0.app))  \($0.direction.rawValue)  \(clean($0.destination))  \($0.port) \($0.transport.title)  \($0.action.rawValue)"
            }.joined(separator: "\n"))
        }
        var data = Data()
        switch format {
        case .csv:
            data.append(contentsOf: "last_seen,application,identifier,host,ip,port,protocol,direction,action,connections,bytes_in,bytes_out\r\n".utf8)
            for row in rows {
                let fields = [row.lastSeen.formatted(.iso8601), row.app.name, row.app.id, row.endpoint.host ?? "", row.endpoint.ip,
                              String(row.endpoint.port), row.endpoint.transport.rawValue, row.direction.rawValue, row.verdict.action.rawValue,
                              String(row.connectionCount), String(row.bytesReceived), String(row.bytesSent)]
                data.append(contentsOf: (fields.map(csvField).joined(separator: ",") + "\r\n").utf8)
            }
        case .jsonl:
            for row in rows { data.append(try Self.json(row)) }
        }
        guard json else { return Output(data: data) }
        return Output(data: try Self.json(["format": format.rawValue, "data": String(decoding: data, as: UTF8.self)]))
    }

    private static func csvField(_ value: String) -> String {
        // Host and application names may be interpreted as spreadsheet formulas.
        let first = value.trimmingCharacters(in: .whitespacesAndNewlines).first
        let prefix = first.map { "=+-@".contains($0) } == true ? "'" : ""
        return "\"" + prefix + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
