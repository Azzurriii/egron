import Foundation

public enum BlocklistEntryKind: String, Sendable, Codable, Hashable {
    case host, domain, ip, cidr
    /// "Host", "Domain + subdomains", "IP", "CIDR"
    public var title: String {
        switch self { case .host: "Host"; case .domain: "Domain + subdomains"; case .ip: "IP"; case .cidr: "CIDR" }
    }
}

/// One line of a blocklist: `host.example`, `*.domain.example` (domain and all subdomains), an IP, or a CIDR.
public struct BlocklistEntry: Sendable, Hashable, Codable {
    /// The entry as written, normalised (lowercase).
    public let value: String
    public let kind: BlocklistEntryKind

    /// Parses one entry. Returns `nil` for anything that is not a valid host, wildcard domain, IP or CIDR.
    public init?(_ raw: String) {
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

/// Where a list came from. Egron only has lists the user imports from a file on this Mac; nothing is downloaded.
public enum BlocklistSource: Sendable, Hashable, Codable {
    /// A local file the user imported. Read as data only; the entries are copied into Egron's database.
    case imported(path: String)
}

public enum BlocklistStatus: String, Sendable, Hashable, Codable {
    case on, off
    public var title: String { self == .on ? "On" : "Off" }
}

public struct Blocklist: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    /// Longer description for the inspector.
    public var summary: String
    public var source: BlocklistSource
    public var isEnabled: Bool
    public var entries: [BlocklistEntry]
    /// Connections this list blocked since local midnight (`AppModel` resets it when the day changes).
    public var blockedToday: Int
    /// When the entries were last read from the file.
    public var updatedAt: Date
    public var sortOrder: Int

    public init(id: UUID = UUID(), name: String, summary: String = "", source: BlocklistSource, isEnabled: Bool = true,
                entries: [BlocklistEntry] = [], blockedToday: Int = 0, updatedAt: Date = Date(), sortOrder: Int = 0) {
        self.id = id; self.name = name; self.summary = summary; self.source = source; self.isEnabled = isEnabled
        self.entries = entries; self.blockedToday = blockedToday; self.updatedAt = updatedAt; self.sortOrder = sortOrder
    }

    /// Number of entries (the engine evaluates all of them).
    public var entryCount: Int { entries.count }

    public var status: BlocklistStatus { isEnabled ? .on : .off }

    /// "Imported file"
    public var sourceDescription: String {
        switch source { case .imported: "Imported file" }
    }
    /// The file the list was imported from.
    public var location: String {
        switch source { case .imported(let p): p }
    }

    /// "Domains, IPs", "Domains, CIDR"
    public var containedKinds: String {
        var seen: [String] = []
        for e in entries {
            let t: String
            switch e.kind { case .host, .domain: t = "Domains"; case .ip: t = "IPs"; case .cidr: t = "CIDR" }
            if !seen.contains(t) { seen.append(t) }
        }
        return seen.isEmpty ? "Empty" : seen.joined(separator: ", ")
    }
}

/// Fast lookup structure for the entries of all enabled blocklists. Built once per configuration change.
public struct BlocklistIndex: Sendable {
    struct Source: Sendable { var listID: UUID; var entry: String }
    private var hosts: [String: Source] = [:]
    private var domains: [String: Source] = [:]
    private var addresses: [IPAddress: Source] = [:]
    private var ranges: [(CIDR, Source)] = []

    public init(lists: [Blocklist]) {
        for list in lists {
            for e in list.entries {
                let src = Source(listID: list.id, entry: e.value)
                switch e.kind {
                case .host: hosts[e.value] = hosts[e.value] ?? src
                case .domain:
                    let d = String(e.value.dropFirst(2))
                    domains[d] = domains[d] ?? src
                case .ip: if let ip = IPAddress(e.value) { addresses[ip] = addresses[ip] ?? src }
                case .cidr: if let c = CIDR(e.value) { ranges.append((c, src)) }
                }
            }
        }
    }

    public struct Hit: Sendable, Hashable {
        public var listID: UUID
        public var entry: String
        /// Specificity of the matching entry, comparable with rule specificity.
        public var specificity: Specificity
    }

    /// The most specific entry matching a host name and/or address.
    public func match(host: String?, ip: String?) -> Hit? {
        var best: Hit?
        func consider(_ s: Source, _ spec: Specificity) {
            if best == nil || spec > best!.specificity { best = Hit(listID: s.listID, entry: s.entry, specificity: spec) }
        }
        func spec(rank: Int, detail: Int) -> Specificity {
            Specificity(serverRank: rank, serverDetail: detail, portRank: 0, appRank: 0, extras: 0)
        }
        if let host {
            let h = DomainName.normalize(host)
            if let s = hosts[h] { consider(s, spec(rank: 4, detail: 0)) }
            var labels = h.split(separator: ".").map(String.init)
            while labels.count >= 2 {
                let candidate = labels.joined(separator: ".")
                if let s = domains[candidate] { consider(s, spec(rank: 3, detail: labels.count)) }
                labels.removeFirst()
            }
        }
        if let ip, let addr = IPAddress(ip) {
            if let s = addresses[addr] { consider(s, spec(rank: 4, detail: 0)) }
            for (cidr, s) in ranges where cidr.contains(addr) { consider(s, spec(rank: 2, detail: cidr.prefixLength)) }
        }
        return best
    }
}
