import Foundation

/// The JSON format for exporting and importing rules. Importing is pure data decoding plus validation:
/// nothing in the file is ever executed, fetched or resolved.
public struct RulesArchive: Codable, Sendable, Equatable {
    public static let currentVersion = 1
    public static let maxBytes = 20 * 1024 * 1024

    public var version: Int
    public var exportedAt: Date
    public var groups: [RuleGroup]
    public var rules: [Rule]
    public var appGroups: [AppGroup]

    public init(version: Int = RulesArchive.currentVersion, exportedAt: Date = Date(), groups: [RuleGroup], rules: [Rule], appGroups: [AppGroup] = []) {
        self.version = version; self.exportedAt = exportedAt; self.groups = groups; self.rules = rules; self.appGroups = appGroups
    }

    public enum ImportError: Error, Equatable, LocalizedError {
        case tooLarge, unsupportedVersion(Int), invalid(String)
        public var errorDescription: String? {
            switch self {
            case .tooLarge: "The file is too large to be a rules export."
            case .unsupportedVersion(let v): "This rules file uses format version \(v), which this version of Egron does not understand."
            case .invalid(let m): "The rules file is not valid: \(m)"
            }
        }
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }

    /// Decodes and validates. Throws `ImportError` for anything malformed; never partially imports.
    public static func decode(_ data: Data) throws -> RulesArchive {
        guard data.count <= maxBytes else { throw ImportError.tooLarge }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let archive: RulesArchive
        do { archive = try d.decode(RulesArchive.self, from: data) }
        catch { throw ImportError.invalid(String(describing: error)) }
        guard archive.version <= currentVersion else { throw ImportError.unsupportedVersion(archive.version) }
        let groupIDs = Set(archive.groups.map(\.id))
        for rule in archive.rules {
            if let issue = RuleValidator.validate(rule).first { throw ImportError.invalid("rule “\(rule.displayName())”: \(issue)") }
            if !groupIDs.contains(rule.groupID) { throw ImportError.invalid("rule “\(rule.displayName())” refers to a missing group") }
        }
        return archive
    }
}

public enum RuleValidator {
    /// Problems that make a rule unusable. Empty means valid.
    public static func validate(_ rule: Rule) -> [String] {
        var issues: [String] = []
        switch rule.condition.server {
        case .host(let h): if !DomainName.isValid(h) { issues.append("“\(h)” is not a valid host name") }
        case .domain(let d): if !DomainName.isValid(d) { issues.append("“\(d)” is not a valid domain") }
        case .any, .cidr: break
        }
        if case .range(let lo, let hi) = rule.condition.port, lo > hi { issues.append("port range \(lo) to \(hi) is reversed") }
        if case .single(let p) = rule.condition.port, p == 0 { issues.append("port 0 is not valid") }
        if rule.priority < -1_000_000 || rule.priority > 1_000_000 { issues.append("priority out of range") }
        return issues
    }
}

/// Reads blocklist files as data: one entry per line, `#` comments, optional hosts-file format
/// (`0.0.0.0 domain`). Lines that are not a host, `*.domain`, IP or CIDR are counted as rejected, never executed.
public enum BlocklistParser {
    public struct Result: Sendable {
        public var entries: [BlocklistEntry]
        public var rejectedLines: Int
        public var duplicates: Int
    }
    public static let maxBytes = 64 * 1024 * 1024

    public static func parse(_ text: String) -> Result {
        var seen = Set<String>(), entries: [BlocklistEntry] = [], rejected = 0, dupes = 0
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine
            if let hash = line.firstIndex(of: "#") { line = line[..<hash] }
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard !fields.isEmpty else { continue }
            // hosts-file format: "0.0.0.0 ads.example" or "127.0.0.1 ads.example"
            let candidate: Substring
            if fields.count >= 2, ["0.0.0.0", "127.0.0.1", "::1", "::"].contains(String(fields[0])) { candidate = fields[1] }
            else if fields.count == 1 { candidate = fields[0] }
            else { rejected += 1; continue }
            guard let entry = BlocklistEntry(String(candidate)) else { rejected += 1; continue }
            if seen.insert(entry.value).inserted { entries.append(entry) } else { dupes += 1 }
        }
        return Result(entries: entries, rejectedLines: rejected, duplicates: dupes)
    }
}
