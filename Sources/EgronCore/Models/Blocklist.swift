import Foundation

public enum BlocklistEntryKind: String, Sendable, Codable, Hashable {
    case host, domain, ip, cidr
}

/// One line of a blocklist: `host.example`, `*.domain.example` (domain and all subdomains), an IP, or a CIDR.
public struct BlocklistEntry: Sendable, Hashable, Codable {
    public let value: String
    public let kind: BlocklistEntryKind

    /// Parses one entry. Returns `nil` for anything that is not a valid host, wildcard domain, IP or CIDR.
    public init?(_ raw: String) {
        // Almost all subscription lines and persisted values are already canonical DNS names.
        // Keep the original string storage and avoid asking inet_pton to parse each domain twice.
        if let entry = Self(canonicalName: raw[...]) {
            self = entry
            return
        }
        let v = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !v.isEmpty else { return nil }
        if v.contains("/") {
            guard let c = CIDR(v) else { return nil }
            self.value = c.description; self.kind = c.isSingleAddress ? .ip : .cidr
        } else if let ip = IPAddress(v) {
            self.value = ip.description; self.kind = .ip
        } else if v.hasPrefix("*.") {
            let d = String(v.dropFirst(2))
            guard DomainName.isValid(d), d.contains(".") else { return nil }
            self.value = "*." + DomainName.normalize(d); self.kind = .domain
        } else {
            guard DomainName.isValid(v) else { return nil }
            self.value = DomainName.normalize(v); self.kind = .host
        }
    }

    /// A strict subset of the general parser. Leave number-only names to the IP parser.
    init?(canonicalName name: Substring) {
        let bytes = name.utf8
        let wildcard = bytes.starts(with: [42, 46]) // *.
        let domain = bytes.dropFirst(wildcard ? 2 : 0)
        guard domain.count <= 253 else { return nil }
        var length = 0, hasDot = false, hasLetter = false, hyphen = false
        for byte in domain {
            switch byte {
            case 46: // .
                guard length > 0, !hyphen else { return nil }
                hasDot = true
                length = 0
                continue
            case 45: if length == 0 { return nil } // -
            case 97...122, 95: hasLetter = true // a-z, _
            case 48...57: break
            default: return nil
            }
            hyphen = byte == 45
            length += 1
            if length > 63 { return nil }
        }
        guard length > 0, !hyphen, hasLetter, !wildcard || hasDot else { return nil }
        value = String(name)
        kind = wildcard ? .domain : .host
    }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let e = BlocklistEntry(s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid blocklist entry"))
        }
        self = e
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(value)
    }
}

/// Where a list came from: a file imported from this Mac, the known trackers built into Egron (`TrackerCatalog`), or
/// an HTTPS address the user subscribed to, which Egron downloads again every week (`BlocklistDownload`).
public enum BlocklistSource: Sendable, Hashable, Codable {
    case imported(path: String)
    case ruleGroup(UUID)
    /// `version` is the `TrackerCatalog.version` the entries came from.
    case builtIn(version: Int)
    case remote(url: URL)
}

public enum BlocklistStatus: String, Sendable, Hashable, Codable {
    case on, off, reportOnly
}

public struct Blocklist: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var summary: String
    public var source: BlocklistSource
    // Keep the original flag false in report mode, including for older readers and the filter.
    private var reportOnly: Bool?
    public var isEnabled: Bool {
        didSet { if isEnabled { reportOnly = nil } }
    }
    public var entries: [BlocklistEntry]
    /// Connections this list blocked since local midnight (`AppModel` resets it when the day changes).
    public var blockedToday: Int
    /// When the entries last changed. `BlocklistVersion` keys on it, so it moves only when they do.
    public var updatedAt: Date
    public var sortOrder: Int
    /// A subscribed list: when Egron last downloaded it, whether or not the entries changed.
    public var checkedAt: Date?
    /// HTTP validator from the last successful direct subscription download.
    public var eTag: String?
    /// A subscribed list: why the last download failed, until one succeeds. The list keeps its last good entries.
    public var lastError: String?
    /// Lines of the last import or download that were not a domain, address or range.
    public var skippedLines: Int?

    public init(id: UUID = UUID(), name: String, summary: String = "", source: BlocklistSource, isEnabled: Bool = true,
                entries: [BlocklistEntry] = [], blockedToday: Int = 0, updatedAt: Date = Date(), sortOrder: Int = 0) {
        self.id = id; self.name = name; self.summary = summary; self.source = source; self.isEnabled = isEnabled
        self.entries = entries; self.blockedToday = blockedToday; self.updatedAt = updatedAt; self.sortOrder = sortOrder
    }

    public var entryCount: Int { entries.count }

    public var status: BlocklistStatus {
        get { isEnabled ? .on : reportOnly == true ? .reportOnly : .off }
        set {
            isEnabled = newValue == .on
            reportOnly = newValue == .reportOnly ? true : nil
        }
    }

    public var location: String {
        switch source {
        case .ruleGroup: name
        case .imported(let p): p
        case .builtIn: "Egron"
        case .remote(let url): url.absoluteString
        }
    }
    public var ruleGroupID: UUID? { if case .ruleGroup(let id) = source { id } else { nil } }
    public var isBuiltIn: Bool { if case .builtIn = source { true } else { false } }
    public var remoteURL: URL? { if case .remote(let url) = source { url } else { nil } }
}

/// Fast lookup structure for the entries of all enabled blocklists. Built once per configuration change.
public struct BlocklistIndex: Sendable {
    struct Source: Sendable { var listID: UUID; var entry: String }
    private var hosts: [String: UUID] = [:]
    private var domains: [String: UUID] = [:]
    private var addresses: [IPAddress: Source] = [:]
    // Group networks by address family and prefix. A lookup visits only populated
    // prefix lengths, longest first, independent of how many networks a list contains.
    private struct Networks: Sendable {
        var byPrefix: [Int: [UInt128: Source]] = [:]
        var lengths: [Int] = []

        private func key(_ address: IPAddress) -> UInt128 {
            address.bytes.reduce(0) { ($0 << 8) | UInt128($1) }
        }

        mutating func insert(_ range: CIDR, source: Source) {
            let prefix = range.prefixLength
            if byPrefix[prefix] == nil {
                lengths.append(prefix)
                lengths.sort(by: >)
            }
            let bits = key(range.network) >> (range.network.bitWidth - prefix)
            if byPrefix[prefix]?[bits] == nil { byPrefix[prefix, default: [:]][bits] = source }
        }

        func match(_ address: IPAddress) -> (Source, Int)? {
            let bits = key(address)
            for prefix in lengths {
                if let hit = byPrefix[prefix]?[bits >> (address.bitWidth - prefix)] { return (hit, prefix) }
            }
            return nil
        }
    }
    private var v4 = Networks()
    private var v6 = Networks()

    public init(lists: [Blocklist]) {
        // Reserve by kind to avoid a second large hash table during a resize.
        var hostCount = 0, domainCount = 0
        for list in lists {
            for entry in list.entries {
                if entry.kind == .host { hostCount += 1 }
                if entry.kind == .domain { domainCount += 1 }
            }
        }
        hosts.reserveCapacity(hostCount)
        domains.reserveCapacity(domainCount)
        for list in lists {
            for e in list.entries {
                let src = Source(listID: list.id, entry: e.value)
                switch e.kind {
                case .host: if hosts[e.value] == nil { hosts[e.value] = list.id }
                case .domain: if domains[e.value] == nil { domains[e.value] = list.id }
                case .ip: if let ip = IPAddress(e.value) { addresses[ip] = addresses[ip] ?? src }
                case .cidr:
                    if let c = CIDR(e.value) {
                        if c.network.isIPv4 { v4.insert(c, source: src) } else { v6.insert(c, source: src) }
                    }
                }
            }
        }
    }

    public struct Hit: Sendable, Hashable {
        public var listID: UUID
        public var entry: String
        public var specificity: Specificity
    }

    public func match(host: String?, ip: String?) -> Hit? {
        var best: Hit?
        func consider(_ s: Source, _ spec: Specificity) {
            if best == nil || spec > best!.specificity { best = Hit(listID: s.listID, entry: s.entry, specificity: spec) }
        }
        func spec(rank: Int, detail: Int) -> Specificity {
            Specificity(serverRank: rank, serverDetail: detail, portRank: 0, appRank: 0, extras: 0)
        }
        if let host, !hosts.isEmpty || !domains.isEmpty {
            let h = DomainName.normalize(host)
            if let id = hosts[h] { return Hit(listID: id, entry: h, specificity: spec(rank: 4, detail: 0)) }
            if !domains.isEmpty {
                // Preserve the original handling of empty labels. No valid domain exceeds 127 labels.
                let labels = h.split(separator: ".").suffix(127)
                for i in labels.indices where labels.endIndex - i >= 2 {
                    let candidate = "*." + labels[i...].joined(separator: ".")
                    if let id = domains[candidate] {
                        best = Hit(listID: id, entry: candidate, specificity: spec(rank: 3, detail: labels.endIndex - i))
                        break // Longest domain wins, but an exact address can still beat it.
                    }
                }
            }
        }
        if !addresses.isEmpty || !v4.lengths.isEmpty || !v6.lengths.isEmpty, let ip, let addr = IPAddress(ip) {
            if let s = addresses[addr] { consider(s, spec(rank: 4, detail: 0)) }
            if best == nil, let (source, prefix) = (addr.isIPv4 ? v4 : v6).match(addr) {
                consider(source, spec(rank: 2, detail: prefix))
            }
        }
        return best
    }
}
