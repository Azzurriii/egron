import EgronCore
import Foundation

enum Command: Sendable {
    case help, status, explain(Probe)
    case rules, addRule(NewRule), importRules(String), exportRules
    case change(CLIChange), profiles, blocklists
    case history(since: Date?, format: HistoryFormat?)
}

enum HistoryFormat: String, Sendable { case csv, jsonl }

struct NewRule: Sendable {
    let action: RuleAction
    let app: String?
    let server: ServerMatcher
    let port: UInt16?
    let transport: TransportProtocol?
    let direction: TrafficDirection
    let group: UUID?
}

struct Probe: Sendable {
    let app: String
    let host: String?
    let address: String?
    let port: UInt16
    let transport: TransportProtocol
    let direction: TrafficDirection
}

private struct UsageError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Arguments: Sendable {
    let json: Bool
    let command: Command

    static let help = """
    Usage: egron [--json] <command>

      status
      explain --app <path-or-bundle-id> (--host <name> | --address <ip>)
              [--port <1-65535>] [--tcp | --udp] [--incoming]
      rules list | remove <uuid> | enable <uuid> | disable <uuid>
      rules add <allow|deny|ask> (--host <name> | --domain <domain> | --address <ip>)
                [--app <path-or-bundle-id>] [--port <1-65535>] [--tcp | --udp]
                [--incoming] [--group <uuid>]
      rules export | import <file>
      mode alert | silent-allow | silent-deny
      profile list | activate <name>
      blocklist list | enable <uuid> | disable <uuid>
      history list [--since <date>]
      history export --format csv|jsonl [--since <date>]
      help | -h | --help

    Use --json once anywhere for machine-readable output.
    Explain defaults to outgoing TCP on port 443. It does no DNS lookups.
    Dates are YYYY-MM-DD at midnight UTC or ISO 8601 timestamps with a time zone.
    Rules default to outgoing, any app, any port and any protocol.
    Rules import reads a RulesArchive JSON file.
    Exports go to standard output. Changes require the running Egron app.
    """

    init(_ args: [String]) throws {
        let words = args.filter { $0 != "--json" }
        guard args.count - words.count <= 1 else { throw UsageError("Duplicate --json") }
        json = words.count != args.count
        if words.last == "--help" || words.last == "-h" { command = .help; return }
        var parser = Parser(words: words[...])
        command = try parser.parse()
        if let extra = parser.words.first { throw UsageError("Unexpected argument \(extra)") }
    }
}

private struct Parser {
    var words: ArraySlice<String>

    mutating func value(_ label: String) throws -> String {
        guard let word = words.popFirst(), !word.hasPrefix("-"),
              !word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw UsageError("Expected \(label)")
        }
        return word
    }

    mutating func identifier() throws -> UUID {
        guard let id = UUID(uuidString: try value("a UUID")) else { throw UsageError("Invalid UUID") }
        return id
    }

    mutating func parse() throws -> Command {
        switch words.popFirst() {
        case nil, "help", "-h", "--help": return .help
        case "status": return .status
        case "explain": return try connection(adding: nil)
        case "history": return try history()
        case "rules":
            switch words.popFirst() {
            case "list": return .rules
            case "export": return .exportRules
            case "add":
                guard let action = RuleAction(rawValue: try value("a rule action")) else {
                    throw UsageError("Expected rules add allow, deny or ask")
                }
                return try connection(adding: action)
            case "import": return .importRules(try value("a RulesArchive file"))
            case "remove": return .change(.removeRule(try identifier()))
            case "enable": return .change(.setRuleEnabled(try identifier(), true))
            case "disable": return .change(.setRuleEnabled(try identifier(), false))
            default: throw UsageError("Expected rules list, add, remove, enable, disable, export or import")
            }
        case "mode":
            switch words.popFirst() {
            case "alert": return .change(.mode(.alert))
            case "silent-allow": return .change(.mode(.silentAllow))
            case "silent-deny": return .change(.mode(.silentDeny))
            default: throw UsageError("Expected mode alert, silent-allow or silent-deny")
            }
        case "profile":
            switch words.popFirst() {
            case "list": return .profiles
            case "activate": return .change(.activateProfile(try value("a profile name")))
            default: throw UsageError("Expected profile list or activate")
            }
        case "blocklist":
            switch words.popFirst() {
            case "list": return .blocklists
            case "enable": return .change(.setBlocklistEnabled(try identifier(), true))
            case "disable": return .change(.setBlocklistEnabled(try identifier(), false))
            default: throw UsageError("Expected blocklist list, enable or disable")
            }
        default: throw UsageError("Unknown command. Run egron --help for usage.")
        }
    }

    mutating func connection(adding action: RuleAction?) throws -> Command {
        var app, host, address: String?
        var server: ServerMatcher?
        var group: UUID?
        var port: UInt16?
        var transport: TransportProtocol?
        var incoming = false
        var seen = Set<String>()
        while let option = words.popFirst() {
            guard seen.insert(option).inserted else { throw UsageError("Duplicate \(option)") }
            switch option {
            case "--app":
                let name = try value("a path or bundle ID after --app")
                guard name.hasPrefix("/") || name.contains(".") && DomainName.isValid(name) else {
                    throw UsageError("--app expects an absolute path or bundle ID")
                }
                app = name
            case "--group" where action != nil:
                group = try identifier()
            case "--host", "--domain":
                guard option == "--host" || action != nil else { throw UsageError("Explain does not accept --domain") }
                guard server == nil else { throw UsageError("Choose only one destination") }
                let name = try value("a hostname")
                guard DomainName.isValid(name), IPAddress(DomainName.normalize(name)) == nil else {
                    throw UsageError("Invalid hostname. Use --address for IP addresses.")
                }
                let normalized = DomainName.normalize(name)
                host = normalized
                server = option == "--host" ? .host(normalized) : .domain(normalized)
            case "--address":
                guard server == nil else { throw UsageError("Choose only one destination") }
                let raw = try value("an IP after --address")
                guard let ip = CIDR(raw), !raw.contains("/") else {
                    throw UsageError("Invalid IP address")
                }
                address = ip.network.description
                server = .cidr(ip)
            case "--port":
                let raw = try value("a port number")
                guard raw.allSatisfy(\.isNumber), let number = UInt16(raw), number > 0 else {
                    throw UsageError("Port must be between 1 and 65535")
                }
                port = number
            case "--tcp", "--udp":
                guard transport == nil else { throw UsageError("Choose either --tcp or --udp") }
                transport = option == "--tcp" ? .tcp : .udp
            case "--incoming": incoming = true
            default: throw UsageError("Unexpected connection option \(option)")
            }
        }
        let direction: TrafficDirection = incoming ? .incoming : .outgoing
        if let action {
            guard let server else { throw UsageError("Choose --host, --domain or --address") }
            return .addRule(NewRule(action: action, app: app, server: server, port: port,
                                    transport: transport, direction: direction, group: group))
        }
        guard let app else { throw UsageError("Explain requires --app") }
        guard server != nil else { throw UsageError("Choose --host or --address") }
        return .explain(Probe(app: app, host: host, address: address, port: port ?? 443,
                              transport: transport ?? .tcp, direction: direction))
    }

    mutating func history() throws -> Command {
        let action = words.popFirst()
        guard action == "list" || action == "export" else { throw UsageError("Expected history list or export") }
        var since: Date?
        var format: HistoryFormat?
        while let option = words.popFirst() {
            switch option {
            case "--since" where since == nil:
                since = try Self.date(value("a date after --since"))
            case "--format" where action == "export" && format == nil:
                format = HistoryFormat(rawValue: try value("csv or jsonl"))
                guard format != nil else { throw UsageError("Expected --format csv or jsonl") }
            default: throw UsageError("Unexpected or repeated history option \(option)")
            }
        }
        if action == "export" && format == nil { throw UsageError("History export requires --format csv or jsonl") }
        return .history(since: since, format: format)
    }

    static func date(_ raw: String) throws -> Date {
        let invalid = UsageError("Expected YYYY-MM-DD or an ISO 8601 timestamp with a time zone")
        // ISO8601DateFormatter can roll invalid dates into the following month.
        guard raw.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}(?:T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]+)?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9]))?/#) != nil else { throw invalid }
        let calendar = DateFormatter()
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = TimeZone(secondsFromGMT: 0)
        calendar.dateFormat = "yyyy-MM-dd"
        calendar.isLenient = false
        guard let day = calendar.date(from: String(raw.prefix(10))) else { throw invalid }
        if raw.count == 10 { return day }
        let formatter = ISO8601DateFormatter()
        if raw.contains(".") { formatter.formatOptions.insert(.withFractionalSeconds) }
        guard let timestamp = formatter.date(from: raw) else { throw invalid }
        return timestamp
    }
}
