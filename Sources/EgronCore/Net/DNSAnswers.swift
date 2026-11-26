import Foundation

/// Reads the addresses out of a DNS response, so a connection made to a bare address can be matched with the name
/// that was looked up for it. Only the question name and the A / AAAA answers are read; nothing else is kept.
public enum DNSMessage {
    /// The name that was asked for and the addresses the response gives for it, or `nil` when `data` is not a
    /// successful response with at least one address. CNAME chains resolve to the name in the question, which is
    /// the name the application asked for and the one rules are written against.
    public static func answers(in data: Data) -> (name: String, addresses: [String])? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12 else { return nil }
        let flags = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        // A response (QR), a standard query (opcode 0), not truncated, no error.
        guard flags & 0x8000 != 0, flags & 0x7800 == 0, flags & 0x0200 == 0, flags & 0x000f == 0 else { return nil }
        let questions = Int(bytes[4]) << 8 | Int(bytes[5]), answerCount = Int(bytes[6]) << 8 | Int(bytes[7])
        guard questions == 1, answerCount > 0 else { return nil }

        var offset = 12
        guard let name = readName(bytes, &offset), !name.isEmpty, offset + 4 <= bytes.count else { return nil }
        offset += 4   // QTYPE, QCLASS

        var addresses: [String] = []
        for _ in 0..<answerCount {
            guard skipName(bytes, &offset), offset + 10 <= bytes.count else { break }
            let type = Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            let recordClass = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            let length = Int(bytes[offset + 8]) << 8 | Int(bytes[offset + 9])
            offset += 10
            guard offset + length <= bytes.count else { break }
            if recordClass == 1, let address = address(type: type, bytes[offset..<offset + length]) { addresses.append(address) }
            offset += length
        }
        guard !addresses.isEmpty, DomainName.isValid(name) else { return nil }
        return (DomainName.normalize(name), addresses)
    }

    private static func address(type: Int, _ data: ArraySlice<UInt8>) -> String? {
        switch (type, data.count) {
        case (1, 4):
            return IPAddress(data.map(String.init).joined(separator: "."))?.description
        case (28, 16):
            let groups = stride(from: data.startIndex, to: data.endIndex, by: 2).map { String(UInt16(data[$0]) << 8 | UInt16(data[$0 + 1]), radix: 16) }
            return IPAddress(groups.joined(separator: ":"))?.description
        default:
            return nil
        }
    }

    /// Reads a possibly compressed name starting at `offset` and moves `offset` past it.
    private static func readName(_ bytes: [UInt8], _ offset: inout Int) -> String? {
        var labels: [String] = []
        var position = offset
        var end: Int?          // where reading continues after the first compression pointer
        var jumps = 0
        while true {
            guard position < bytes.count else { return nil }
            let length = Int(bytes[position])
            if length == 0 { position += 1; break }
            if length & 0xc0 == 0xc0 {
                guard position + 1 < bytes.count, jumps < 16 else { return nil }
                if end == nil { end = position + 2 }
                position = (length & 0x3f) << 8 | Int(bytes[position + 1])
                jumps += 1
                continue
            }
            guard length & 0xc0 == 0, position + 1 + length <= bytes.count else { return nil }
            labels.append(String(decoding: bytes[position + 1..<position + 1 + length], as: UTF8.self))
            position += 1 + length
            guard labels.count <= 127 else { return nil }
        }
        offset = end ?? position
        return labels.joined(separator: ".")
    }

    private static func skipName(_ bytes: [UInt8], _ offset: inout Int) -> Bool {
        while offset < bytes.count {
            let length = Int(bytes[offset])
            if length == 0 { offset += 1; return true }
            if length & 0xc0 == 0xc0 { offset += 2; return offset <= bytes.count }
            guard length & 0xc0 == 0 else { return false }
            offset += 1 + length
        }
        return false
    }
}

/// The names recently looked up, by the address they resolved to. Bounded, and entries expire: an address is
/// only taken to mean a name for a while after that name was resolved to it.
///
/// One address can serve several names (shared hosting, CDNs). The most recent lookup wins, which is the name the
/// connection that follows was most likely made for; it is an inference, not proof.
public struct HostNameCache: Sendable {
    private var entries: [String: (name: String, at: Date)] = [:]
    public let capacity: Int
    public let lifetime: TimeInterval

    public init(capacity: Int = 8192, lifetime: TimeInterval = 2 * 3600) {
        self.capacity = max(16, capacity); self.lifetime = lifetime
    }

    public var count: Int { entries.count }

    public mutating func record(name: String, addresses: [String], at now: Date = Date()) {
        for address in addresses { entries[address] = (name, now) }
        guard entries.count > capacity else { return }
        // Full: drop what expired, and if that is not enough, the older half.
        entries = entries.filter { now.timeIntervalSince($0.value.at) < lifetime }
        if entries.count > capacity {
            let cutoff = entries.values.map(\.at).sorted()[entries.count / 2]
            entries = entries.filter { $0.value.at > cutoff }
        }
    }

    public func name(for address: String, at now: Date = Date()) -> String? {
        guard let hit = entries[address], now.timeIntervalSince(hit.at) < lifetime else { return nil }
        return hit.name
    }
}
