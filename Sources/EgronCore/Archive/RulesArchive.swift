import Foundation

/// JSON format for exporting and importing rules. Import only decodes and validates data; nothing in the file is executed, fetched or resolved.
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

    /// The app and CLI omit session rules that cannot be transferred to another login or Mac.
    public static func export(groups: [RuleGroup], rules: [Rule], appGroups: [AppGroup]) throws -> Data {
        let exportable = rules.filter { $0.lifetime != .untilQuit && $0.lifetime != .untilLogout && $0.lifetime != .untilRestart }
        return try RulesArchive(groups: groups, rules: exportable, appGroups: appGroups).encoded()
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        // An archive can transfer snapshots, never authority to contact a URL.
        var snapshot = self
        snapshot.groups = groups.map(\.localCopy)
        return try e.encode(snapshot)
    }

    /// Decodes and validates. Throws `ImportError` for anything malformed; never partially imports.
    public static func decode(_ data: Data) throws -> RulesArchive {
        guard data.count <= maxBytes else { throw ImportError.tooLarge }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        var archive: RulesArchive
        do { archive = try d.decode(RulesArchive.self, from: data) }
        catch { throw ImportError.invalid(String(describing: error)) }
        guard archive.version <= currentVersion else { throw ImportError.unsupportedVersion(archive.version) }
        archive.groups = archive.groups.map(\.localCopy)
        let groupIDs = Set(archive.groups.map(\.id))
        for rule in archive.rules {
            if let issue = RuleValidator.validate(rule).first { throw ImportError.invalid("rule “\(rule.displayName())”: \(issue)") }
            if !groupIDs.contains(rule.groupID) { throw ImportError.invalid("rule “\(rule.displayName())” refers to a missing group") }
        }
        return archive
    }
}

/// A problem that makes a rule unusable.
public enum RuleIssue: Sendable, Hashable, CustomStringConvertible {
    case invalidHost(String), invalidDomain(String)
    case noCountry, invalidCountry(String)
    case reversedPorts(UInt16, UInt16), portZero
    case noDays, unknownDay, invalidTime

    public var description: String {
        switch self {
        case .invalidHost(let h): "“\(h)” is not a valid host name"
        case .invalidDomain(let d): "“\(d)” is not a valid domain"
        case .noCountry: "no country is chosen"
        case .invalidCountry(let code): "“\(code)” is not a country code"
        case .reversedPorts(let lo, let hi): "port range \(lo) to \(hi) is reversed"
        case .portZero: "port 0 is not valid"
        case .noDays: "the schedule has no days"
        case .unknownDay: "the schedule names a day that does not exist"
        case .invalidTime: "the schedule has a time outside the day"
        }
    }
}

public enum RuleValidator {
    /// Problems that make a rule unusable. Empty means valid.
    public static func validate(_ rule: Rule) -> [RuleIssue] {
        var issues: [RuleIssue] = []
        switch rule.condition.server {
        case .host(let h): if !DomainName.isValid(h) { issues.append(.invalidHost(h)) }
        case .domain(let d): if !DomainName.isValid(d) { issues.append(.invalidDomain(d)) }
        case .country(let codes):
            if codes.isEmpty { issues.append(.noCountry) }
            for code in codes.sorted() where CountryCode.normalize(code) != code { issues.append(.invalidCountry(code)) }
        case .any, .cidr, .appleDomains: break
        }
        if case .range(let lo, let hi) = rule.condition.port, lo > hi { issues.append(.reversedPorts(lo, hi)) }
        if case .single(let p) = rule.condition.port, p == 0 { issues.append(.portZero) }
        if let schedule = rule.schedule { issues += schedule.issues }
        return issues
    }
}

/// Reads a blocklist as data: one entry per line, in any of the common formats. Plain domains (`ads.example`),
/// wildcard domains (`*.example`), hosts files (`0.0.0.0 ads.example`, also with several names on a line), adblock
/// domain rules (`||example^`, which cover the domain and its subdomains), IP addresses and CIDR ranges. `!` starts a
/// comment line, and so does `#` at the start of a line or after a space. Anything else is counted in
/// `rejectedLines` and skipped: adblock rules with options or exceptions, and cosmetic rules (`example.com##.ad`),
/// which hide part of a page and name no server to block.
public enum BlocklistParser {
    public struct Result: Sendable, Equatable {
        public var entries: [BlocklistEntry]
        public var rejectedLines: Int
        public var duplicates: Int
        /// The text holds more than `maxEntries` entries. `entries` stops at the limit and the list must not be used.
        public var isOverLimit = false

        /// Parsed lists are unique. Avoid building two sets when the provider reorders a list.
        public func hasSameEntries(as previous: [BlocklistEntry]) -> Bool {
            guard entries.count == previous.count else { return false }
            if entries == previous { return true }
            var remaining = Set(previous)
            return entries.allSatisfy { remaining.remove($0) != nil }
        }
    }
    public static let maxBytes = 64 * 1024 * 1024
    /// The most entries one list may hold. The app and the filter extension each keep every entry in memory, and the
    /// largest lists in common use stay under half of this.
    public static let maxEntries = 1_000_000

    /// Names every hosts file maps to the Mac itself; they are not servers to block.
    static let hostsFileLocalNames: Set<String> = ["localhost", "localhost.localdomain", "local", "broadcasthost",
                                                   "ip6-localhost", "ip6-loopback", "ip6-localnet", "ip6-mcastprefix",
                                                   "ip6-allnodes", "ip6-allrouters", "ip6-allhosts", "0.0.0.0"]
    static let hostsFileTargets: Set<String> = ["0.0.0.0", "127.0.0.1", "::1", "::", "255.255.255.255", "fe80::1%lo0", "ff00::0",
                                                "ff02::1", "ff02::2", "ff02::3"]

    public static func parse(_ text: String, maxEntries: Int = BlocklistParser.maxEntries) -> Result {
        var seen = Set<String>(), entries: [BlocklistEntry] = [], rejected = 0, dupes = 0
        func record(_ entry: BlocklistEntry) -> Bool {
            guard seen.insert(entry.value).inserted else { dupes += 1; return true }
            guard entries.count < maxEntries else { return false }
            entries.append(entry)
            return true
        }
        // Stream lines so the entry limit also bounds work on a file with millions of lines.
        var remaining = text[...]
        var overLimit = false
        lines: while !remaining.isEmpty {
            // Scan ASCII a byte at a time. Keep Character's CRLF and Unicode newline semantics.
            let boundary = remaining.utf8.firstIndex { (10...13).contains($0) || $0 >= 128 }
            let end: String.Index
            if let boundary, remaining.utf8[boundary] >= 128 {
                end = remaining.firstIndex(where: \.isNewline) ?? remaining.endIndex
            } else {
                end = boundary ?? remaining.endIndex
            }
            let rawLine = remaining[..<end]
            remaining = remaining[end...].dropFirst()
            if rawLine.utf8.count <= 255, let entry = BlocklistEntry(canonicalName: rawLine) {
                if !record(entry) { overLimit = true; break }
                continue
            }
            // The common hosts-file line is a target, one space or tab, and one canonical name.
            if let space = rawLine.utf8.firstIndex(where: { $0 == 32 || $0 == 9 }),
               rawLine[..<space].utf8.count <= 16, rawLine[space] == " " || rawLine[space] == "\t",
               hostsFileTargets.contains(String(rawLine[..<space])),
               let entry = BlocklistEntry(canonicalName: rawLine[space...].dropFirst()) {
                if !hostsFileLocalNames.contains(entry.value), !record(entry) { overLimit = true; break }
                continue
            }
            var fields = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if let first = fields.first?.first, first == "!" || first == "[" { continue }
            if let comment = fields.firstIndex(where: { $0.hasPrefix("#") }) { fields.removeSubrange(comment...) }
            guard !fields.isEmpty else { continue }
            // A `#` inside a field is an adblock cosmetic rule (`example.com##.ad`), not a comment after a domain.
            if fields.contains(where: { $0.contains("#") }) { rejected += 1; continue }
            let candidates: [String]
            if fields.count >= 2, hostsFileTargets.contains(String(fields[0])) {
                candidates = fields.dropFirst().filter { !hostsFileLocalNames.contains($0.lowercased()) }.map { String($0) }
                if candidates.isEmpty { continue }
            } else if fields.count == 1 {
                candidates = [adblockDomain(fields[0]).map { "*." + $0 } ?? String(fields[0])]
            } else { rejected += 1; continue }
            var invalid = false
            for candidate in candidates {
                guard let entry = BlocklistEntry(candidate) else { invalid = true; continue }
                if !record(entry) { overLimit = true; break lines }
            }
            if invalid { rejected += 1 }
        }
        return Result(entries: entries, rejectedLines: rejected, duplicates: dupes, isOverLimit: overLimit)
    }

    /// The domain of `||example.com^`, or `nil` for a rule with options or a path.
    private static func adblockDomain(_ field: Substring) -> String? {
        guard field.hasPrefix("||"), field.hasSuffix("^") else { return nil }
        let domain = field.dropFirst(2).dropLast()
        return domain.isEmpty || domain.contains(where: { "/^$*|".contains($0) }) ? nil : String(domain)
    }
}
