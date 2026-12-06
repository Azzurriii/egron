import Foundation

/// A named list of servers a rule can name at once. An entry is an address or range ("10.0.0.0/8", "10.0.0.5-10.0.0.40"), a host name
/// ("example.com", that name only) or a domain with its subdomains ("*.example.com").
public struct HostGroup: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var entries: [String]

    public init(id: UUID = UUID(), name: String, entries: [String] = []) {
        self.id = id; self.name = name; self.entries = entries
    }

    public static let maxEntries = 5_000

    /// What an entry stands for, written the way rules would name it: a range takes several subnets, anything else one.
    /// Empty when the text is none of the accepted forms.
    public static func matchers(for entry: String) -> [ServerMatcher] {
        let text = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = CIDR(text) { return [.cidr(range)] }
        if let subnets = subnets(ofRange: text) { return subnets.map(ServerMatcher.cidr) }
        let isDomain = text.hasPrefix("*.")
        let name = DomainName.normalize(isDomain ? String(text.dropFirst(2)) : text)
        // Digits and dots alone are a mistyped address, not a name.
        guard DomainName.isValid(name), !name.allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" }) else { return [] }
        return [isDomain ? .domain(name) : .host(name)]
    }

    public enum EntryKind: String, Sendable, CaseIterable {
        case address = "Address", subnet = "Subnet", range = "Range", name = "Name", domain = "Domain"
    }

    /// Which of the accepted forms an entry is written in; nil when it is none of them.
    public static func kind(of entry: String) -> EntryKind? {
        let text = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        if let block = CIDR(text) { return block.isSingleAddress && !text.contains("/") ? .address : .subnet }
        switch matchers(for: text).first {
        case .cidr: return .range
        case .host: return .name
        case .domain: return .domain
        default: return nil
        }
    }

    /// How many addresses an entry written in numbers covers; nil for names.
    public static func addressCount(of entry: String) -> Double? {
        let blocks = matchers(for: entry).compactMap { if case .cidr(let block) = $0 { block } else { nil } }
        guard !blocks.isEmpty else { return nil }
        return blocks.reduce(0) { $0 + pow(2, Double($1.network.bitWidth - $1.prefixLength)) }
    }

    public static func isValid(_ entry: String) -> Bool { !matchers(for: entry).isEmpty }

    public var matchers: [ServerMatcher] { entries.flatMap(Self.matchers(for:)) }

    /// The subnets that together are exactly the addresses of "first-last", both included. The last part may be
    /// written as the final number alone ("192.168.1.10-20"). Nil when the text is not such a range.
    static func subnets(ofRange text: String) -> [CIDR]? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let first = IPAddress(parts[0]) else { return nil }
        var end = IPAddress(parts[1])
        if end == nil, first.isIPv4, UInt8(parts[1]) != nil {
            end = IPAddress(first.bytes.prefix(3).map(String.init).joined(separator: ".") + "." + parts[1])
        }
        guard let last = end, first.bytes.count == last.bytes.count, !last.bytes.lexicographicallyPrecedes(first.bytes) else { return nil }
        var subnets: [CIDR] = []
        var next = first.bytes
        while true {
            // The widest subnet that starts here and does not pass the end.
            var host = 0
            while host < first.bitWidth, !bit(next, host), !last.bytes.lexicographicallyPrecedes(setting(next, lowBits: host + 1)) {
                host += 1
            }
            let address = IPAddress(rawBytes: next)
            guard let subnet = CIDR("\(address.description)/\(first.bitWidth - host)") else { return nil }
            subnets.append(subnet)
            let top = setting(next, lowBits: host)
            guard top.lexicographicallyPrecedes(last.bytes), let following = incremented(top) else { return subnets }
            next = following
        }
    }

    /// Bit `index` counted from the least significant one.
    private static func bit(_ bytes: [UInt8], _ index: Int) -> Bool {
        bytes[bytes.count - 1 - index / 8] & (1 << (index % 8)) != 0
    }

    private static func setting(_ bytes: [UInt8], lowBits: Int) -> [UInt8] {
        var result = bytes
        for index in 0..<lowBits { result[result.count - 1 - index / 8] |= 1 << (index % 8) }
        return result
    }

    private static func incremented(_ bytes: [UInt8]) -> [UInt8]? {
        var result = bytes
        for i in result.indices.reversed() {
            if result[i] == 0xff { result[i] = 0 } else { result[i] += 1; return result }
        }
        return nil
    }
}
