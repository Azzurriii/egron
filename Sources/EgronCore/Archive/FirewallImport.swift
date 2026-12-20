import Foundation

/// Parsed policy only. Assign IDs, timestamps and group membership when the user accepts the preview.
public struct FirewallImport: Sendable {
    public struct Item: Sendable {
        public let condition: RuleCondition
        public let action: RuleAction
        public let enabled: Bool
        public let priority: Bool
        public let notes: String
        public let change: String?

        public func rule(in group: UUID, at date: Date, order: Int) -> Rule {
            Rule(notes: notes, action: action, condition: condition, isEnabled: enabled,
                 createdAt: date, groupID: group, sortOrder: order, isPriority: priority)
        }
    }

    public private(set) var items: [Item] = []
    public private(set) var entries: [BlocklistEntry] = []
    public private(set) var skipped: [String] = []
    public var isEmpty: Bool { items.isEmpty && entries.isEmpty }

    // A short file can expand into many rules, each repeating the same path, notes and server.
    private static let ruleLimit = 20_000
    private var remainingBytes = RulesArchive.maxBytes

    private typealias Object = [String: Any]
    private typealias Resolver = (String) -> AppRef?
    private struct Skip: Error {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    /// Keep disk access out of the mapper, and verify repeated paths just once per file.
    public static func readFile(_ data: Data, littleSnitchOnly: Bool = false) throws -> FirewallImport {
        var cache: [String: AppRef] = [:]
        return try parse(data, littleSnitchOnly: littleSnitchOnly) { path in
            if let ref = cache[path] { return ref }
            let identity = AppIdentityResolver.offlineIdentity(executablePath: path)
            var ref = identity.ref()
            if ref.identifyBy == .signature, let helper = identity.helperBundleID { ref.bundleID = helper }
            if identity.signing.kind == .developerID, ref.teamID == nil {
                ref = identity.ref(by: .path)
            }
            cache[path] = ref
            return ref
        }
    }

    public static func parse(_ data: Data, littleSnitchOnly: Bool = false,
                             resolve: (String) -> AppRef? = { _ in nil }) throws -> FirewallImport {
        guard data.count <= RulesArchive.maxBytes else { throw RulesArchive.ImportError.tooLarge }
        guard let root = try JSONSerialization.jsonObject(with: data) as? Object, !root.isEmpty else {
            throw RulesArchive.ImportError.invalid("Expected a firewall export.")
        }
        var result = FirewallImport()
        if root["rules"] != nil || root.keys.contains(where: { $0.hasPrefix("denied-remote-") }) {
            for key in root.keys.sorted() where !["name", "description", "rules", "denied-remote-notes"].contains(key) {
                guard ["denied-remote-hosts", "denied-remote-domains", "denied-remote-addresses"].contains(key),
                      let values = root[key] as? [String] else {
                    result.skipped.append("Unsupported field: \(key)")
                    continue
                }
                guard values.count <= BlocklistParser.maxEntries - result.entries.count else {
                    throw RulesArchive.ImportError.tooLarge
                }
                for value in values {
                    let raw = key == "denied-remote-domains" ? "*." + value : value
                    guard !raw.contains("\0"), let entry = BlocklistEntry(raw),
                          (key == "denied-remote-domains" && entry.kind == .domain ||
                           key == "denied-remote-hosts" && entry.kind == .host ||
                           key == "denied-remote-addresses" && [.ip, .cidr].contains(entry.kind)) else {
                        result.skipped.append("\(key): Invalid entry \(value)")
                        continue
                    }
                    result.entries.append(entry)
                }
            }
            if let rules = root["rules"] {
                guard let rows = rules as? [Any] else { throw RulesArchive.ImportError.invalid("Expected a rules array.") }
                try result.read(rows, source: "Rule", lulu: false, resolve: resolve)
            }
        } else {
            guard !littleSnitchOnly, let groups = root as? [String: [Any]] else {
                throw RulesArchive.ImportError.invalid("Expected a Little Snitch or LuLu export.")
            }
            for key in groups.keys.sorted() {
                try result.read(groups[key] ?? [], source: String(key.prefix(120)), lulu: true, resolve: resolve)
            }
        }
        return result
    }

    private mutating func read(_ rows: [Any], source: String, lulu: Bool, resolve: Resolver) throws {
        guard rows.count <= Self.ruleLimit else { throw RulesArchive.ImportError.tooLarge }
        for (offset, row) in rows.enumerated() {
            do {
                guard let object = row as? Object else { throw Skip("Expected a rule.") }
                if lulu { try readLuLu(object, resolve: resolve) }
                else { try readLittleSnitch(object, resolve: resolve) }
            } catch let error as Skip {
                skipped.append("\(source) \(offset + 1): \(error.reason)")
            }
        }
    }

    private static func string(_ value: Any?, default fallback: String, field: String) throws -> String {
        guard let value else { return fallback }
        guard let text = value as? String else { throw Skip("Invalid \(field).") }
        return text
    }

    private static func flag(_ value: Any?, field: String) throws -> Bool {
        guard let value else { return false }
        guard let number = value as? NSNumber, number == 0 || number == 1 else { throw Skip("Invalid \(field).") }
        return number.boolValue
    }

    private static func port(_ text: String) throws -> PortMatcher {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard let first = parts.first, let low = UInt16(first), low > 0 else { throw Skip("Invalid port: \(text)") }
        if parts.count == 1 { return .single(low) }
        guard parts.count == 2, let high = UInt16(parts[1]), low <= high else { throw Skip("Invalid port range: \(text)") }
        return .range(low, high)
    }

    private static func path(_ path: String, resolve: Resolver) throws -> (AppMatcher, String?) {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.hasPrefix("/net/"), !path.contains("*"), !path.contains("\0"), path.utf8.count < 1024 else {
            throw Skip("Unsupported process: \(path)")
        }
        let ref = resolve(path) ?? AppRef(name: (path as NSString).lastPathComponent, path: path, identifyBy: .path)
        if ref.identifyBy == .signature { return (.app(ref), "Matches the verified signature even if the program moves.") }
        if ref.appleSigningID != nil { return (.app(ref), "Matches Apple software at the specified path, including updates.") }
        return (.app(ref), ref.pinnedHash == nil ? nil : "Limited to this build at the specified path.")
    }

    private static func process(_ value: String, resolve: Resolver) throws -> (AppMatcher, String?) {
        if value == "any" { return (.any, nil) }
        if value.hasPrefix("identifier.") {
            let parts = value.dropFirst("identifier.".count).split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) }) else {
                throw Skip("Invalid code identifier: \(value)")
            }
            let id = String(parts[1])
            return (.app(AppRef(name: id, bundleID: id, teamID: String(parts[0]))), nil)
        }
        return try path(value, resolve: resolve)
    }

    private static func servers(_ row: Object) throws -> ([ServerMatcher], String?) {
        let keys = ["remote", "remote-addresses", "remote-domains", "remote-hosts"].filter { row[$0] != nil }
        guard keys.count == 1, let key = keys.first else { throw Skip("Expected one remote condition.") }
        if key == "remote" {
            switch row[key] as? String {
            case "any": return ([.any], nil)
            case "local-net":
                let ranges = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "fc00::/7", "fe80::/10"]
                return (ranges.compactMap { CIDR($0).map(ServerMatcher.cidr) }, "Limited to private and link-local ranges. Loopback, multicast and broadcast are excluded.")
            default: throw Skip("Unsupported remote: \(row[key] as? String ?? "invalid value")")
            }
        }
        var values = row[key] as? [String] ?? []
        if let value = row[key] as? String {
            values = key == "remote-addresses" ? value.components(separatedBy: ",") : [value]
        }
        guard !values.isEmpty else { throw Skip("Empty or invalid \(key).") }
        return (try values.map { value in
            let text = value.trimmingCharacters(in: .whitespaces)
            if key == "remote-addresses" {
                guard !text.contains("\0"), let range = CIDR(text) else { throw Skip("Invalid address: \(text)") }
                return .cidr(range)
            }
            guard DomainName.isValid(text) else { throw Skip("Invalid \(key): \(text)") }
            return key == "remote-hosts" ? .host(DomainName.normalize(text)) : .domain(DomainName.normalize(text))
        }, nil)
    }

    private mutating func readLittleSnitch(_ row: Object, resolve: Resolver) throws {
        if row["via"] != nil { throw Skip("Helper process conditions (via) are unsupported.") }
        let supported = ["process", "remote", "remote-addresses", "remote-domains", "remote-hosts", "ports",
                         "direction", "action", "disabled", "priority", "protocol", "notes"]
        if let key = row.keys.sorted().first(where: { !supported.contains($0) }) { throw Skip("Unsupported field: \(key)") }
        guard let process = row["process"] as? String else { throw Skip("Missing process.") }
        let action = try Self.string(row["action"], default: "ask", field: "action")
        let direction = try Self.string(row["direction"], default: "outgoing", field: "direction")
        let priority = try Self.string(row["priority"], default: "regular", field: "priority")
        let proto = try Self.string(row["protocol"], default: "any", field: "protocol").lowercased()
        guard let action = RuleAction(rawValue: action) else { throw Skip("Unsupported action: \(action)") }
        guard let direction = DirectionMatcher(rawValue: direction) else { throw Skip("Unsupported direction: \(direction)") }
        guard ["regular", "high"].contains(priority) else { throw Skip("Unsupported priority: \(priority)") }
        guard let transport = TransportMatcher(rawValue: ["6": "tcp", "17": "udp", "1": "icmp"][proto] ?? proto) else {
            throw Skip("Unsupported protocol: \(proto)")
        }
        let enabled = try !Self.flag(row["disabled"], field: "disabled")
        let notes = try Self.string(row["notes"], default: "", field: "notes")
        let raw = try Self.string(row["ports"], default: "any", field: "ports")
        guard !raw.isEmpty else { throw Skip("Empty ports.") }
        let ports: [PortMatcher] = raw == "any" ? [.any] : try raw.components(separatedBy: ",").map {
            try Self.port($0.trimmingCharacters(in: .whitespaces))
        }
        let (servers, remoteChange) = try Self.servers(row)
        // Bound the Cartesian product before allocating or resolving any executable.
        guard servers.count <= (Self.ruleLimit - items.count) / ports.count else { throw RulesArchive.ImportError.tooLarge }
        for server in servers {
            let bytes = process.utf8.count + notes.utf8.count + server.phrase.utf8.count + 512
            guard bytes <= remainingBytes / ports.count else { throw RulesArchive.ImportError.tooLarge }
            remainingBytes -= bytes * ports.count
        }
        let (app, appChange) = try Self.process(process, resolve: resolve)
        let changes = [appChange, remoteChange].compactMap { $0 }
        for server in servers {
            for port in ports {
                let condition = RuleCondition(app: app, server: server, port: port, transport: transport, direction: direction)
                items.append(Item(condition: condition, action: action, enabled: enabled, priority: priority == "high",
                                  notes: notes, change: changes.isEmpty ? nil : changes.joined(separator: " ")))
            }
        }
    }

    private mutating func readLuLu(_ row: Object, resolve: Resolver) throws {
        guard items.count < Self.ruleLimit else { throw RulesArchive.ImportError.tooLarge }
        if row["expiration"] != nil || row["pid"] != nil { throw Skip("Temporary rule.") }
        let supported = ["key", "uuid", "path", "name", "endpointAddr", "endpointHost", "endpointPort",
                         "creation", "isEndpointAddrRegex", "type", "isDisabled", "isTemporary", "scope", "action", "csInfo"]
        if let key = row.keys.sorted().first(where: { !supported.contains($0) }) { throw Skip("Unsupported field: \(key)") }
        if try Self.flag(row["isTemporary"], field: "temporary") { throw Skip("Temporary rule.") }
        // LuLu now uses the old boolean key for its endpoint type enum.
        let type = row["isEndpointAddrRegex"] ?? 0
        guard let endpointType = type as? Int else { throw Skip("Invalid endpoint type.") }
        if endpointType == 1 { throw Skip("Regular expression endpoint.") }
        guard endpointType == 0 || endpointType == 2 else { throw Skip("Unsupported endpoint pattern.") }
        guard let path = row["path"] as? String, let address = (row["endpointAddr"] ?? row["endpointHost"]) as? String,
              let rawAction = row["action"] as? NSNumber, CFGetTypeID(rawAction) != CFBooleanGetTypeID(),
              rawAction == 0 || rawAction == 1 else { throw Skip("Invalid path, endpoint or action.") }
        let enabled = try !Self.flag(row["isDisabled"], field: "disabled")
        guard let rawPort = row["endpointPort"] as? String else { throw Skip("Missing endpoint port.") }
        let port: PortMatcher = rawPort == "*" ? .any : try Self.port(rawPort)
        let server: ServerMatcher
        guard !address.contains("\0") else { throw Skip("Invalid address.") }
        if endpointType == 2 {
            guard let range = CIDR(address) else { throw Skip("Invalid address range: \(address)") }
            server = .cidr(range)
        } else if address == "*" { server = .any }
        else if let range = CIDR(address) { server = .cidr(range) }
        else if DomainName.isValid(address) { server = .host(DomainName.normalize(address)) }
        else if let host = row["endpointHost"] as? String, DomainName.isValid(host),
                let url = URL(string: address), ["http", "https"].contains(url.scheme), url.host == host {
            server = .host(DomainName.normalize(host))
        }
        else { throw Skip("Unsupported endpoint: \(address)") }

        if let info = row["csInfo"], !(info is Object) { throw Skip("Invalid signing information.") }
        let app: AppMatcher
        var change: String?
        if path == "*" { app = .any }
        else if let info = row["csInfo"] as? Object, let id = info["signatureIdentifier"] as? String, !id.isEmpty {
            let authority = (info["signatureAuthorities"] as? [String])?.first ?? ""
            let suffix = authority.contains("(") ? String(authority.split(separator: "(").last ?? "") : ""
            let team = info["teamID"] as? String ?? (suffix.hasSuffix(")") ? String(suffix.dropLast()) : "")
            if info["signatureSigner"] as? Int == 1 {
                app = .app(AppRef(name: id, bundleID: id))
            } else if !team.isEmpty {
                app = .app(AppRef(name: id, bundleID: id, teamID: team))
            } else {
                (app, change) = try Self.path(path, resolve: resolve)
                guard case .app(let ref) = app, ref.identifyBy == .path || ref.bundleID == id else {
                    throw Skip("Signing identifier differs from the installed app.")
                }
                change = "No signing team in the export. Uses the program at \(path)."
            }
        } else { (app, change) = try Self.path(path, resolve: resolve) }
        if row["scope"] as? Int == 2 {
            change = [change, "Matches this program only. Child processes are excluded."].compactMap { $0 }.joined(separator: " ")
        }
        items.append(Item(condition: RuleCondition(app: app, server: server, port: port),
                          action: rawAction == 1 ? .allow : .deny, enabled: enabled, priority: false, notes: "", change: change))
    }
}
