import Foundation

/// A decoded value from the data section of a MaxMind DB (MMDB) file.
public indirect enum MMDBValue: Sendable, Equatable {
    case string(String)
    case double(Double)
    case bytes(Data)
    case uint(UInt64)
    case int(Int64)
    case bool(Bool)
    case map([String: MMDBValue])
    case array([MMDBValue])

    public subscript(key: String) -> MMDBValue? {
        if case .map(let m) = self { return m[key] }
        return nil
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .uint(let u): return Double(u)
        case .int(let i): return Double(i)
        default: return nil
        }
    }
}

public enum MMDBError: Error, Equatable, Sendable {
    case metadataNotFound
    case unsupportedRecordSize(Int)
    case corrupt(String)
}

/// Reader for the MaxMind DB binary format (spec v2.0), written against the
/// public format specification. Works with any MMDB file (DB-IP, GeoLite2,
/// country or city level); the file is memory-mapped and never leaves the Mac.
///
/// The reader is immutable after `init`, so it is safe to share across threads.
public final class MMDBReader: Sendable {
    public struct Metadata: Sendable {
        public let nodeCount: Int
        public let recordSize: Int
        public let ipVersion: Int
        public let databaseType: String
        public let buildEpoch: Date
        public let description: String?
    }

    public let metadata: Metadata
    private let data: Data
    private let searchTreeSize: Int
    private let dataSectionStart: Int
    /// Node reached after walking the 96 zero bits that prefix IPv4 addresses
    /// inside an IPv6 tree.
    private let ipv4Start: Int

    private static let marker = Data([0xAB, 0xCD, 0xEF] + Array("MaxMind.com".utf8))
    private static let maxDepth = 64

    public convenience init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    public init(data: Data) throws {
        self.data = data
        let searchFrom = max(data.startIndex, data.endIndex - 128 * 1024)
        guard let range = data.range(of: Self.marker, options: .backwards, in: searchFrom..<data.endIndex) else {
            throw MMDBError.metadataNotFound
        }
        var cursor = range.upperBound - data.startIndex
        let meta = try Self.decode(data, at: &cursor, base: cursor, depth: 0)
        guard let nodeCount = meta["node_count"]?.doubleValue.map(Int.init),
              let recordSize = meta["record_size"]?.doubleValue.map(Int.init),
              let ipVersion = meta["ip_version"]?.doubleValue.map(Int.init) else {
            throw MMDBError.corrupt("metadata is missing required keys")
        }
        guard [24, 28, 32].contains(recordSize) else { throw MMDBError.unsupportedRecordSize(recordSize) }
        let epoch = meta["build_epoch"]?.doubleValue ?? 0
        metadata = Metadata(
            nodeCount: nodeCount,
            recordSize: recordSize,
            ipVersion: ipVersion,
            databaseType: meta["database_type"]?.stringValue ?? "",
            buildEpoch: Date(timeIntervalSince1970: epoch),
            description: meta["description"]?["en"]?.stringValue
        )
        searchTreeSize = nodeCount * recordSize * 2 / 8
        dataSectionStart = searchTreeSize + 16
        guard dataSectionStart <= data.count else { throw MMDBError.corrupt("search tree exceeds file size") }

        var node = 0
        if ipVersion == 6 {
            for _ in 0..<96 where node < nodeCount {
                node = Self.record(data, node: node, bit: 0, recordSize: recordSize)
            }
        }
        ipv4Start = node
    }

    /// Looks up a textual IPv4 or IPv6 address. Returns `nil` for addresses the
    /// database has no record for, and for strings that are not IP addresses.
    public func lookup(_ address: String) -> MMDBValue? {
        guard let bytes = Self.parse(address) else { return nil }
        return lookup(bytes: bytes)
    }

    /// Looks up a raw address: 4 bytes for IPv4, 16 bytes for IPv6.
    public func lookup(bytes: [UInt8]) -> MMDBValue? {
        var bytes = bytes
        // IPv4-mapped IPv6 (::ffff:a.b.c.d) is looked up as IPv4.
        if bytes.count == 16, bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            bytes = Array(bytes[12...])
        }
        var node: Int
        switch bytes.count {
        case 4: node = ipv4Start
        case 16:
            guard metadata.ipVersion == 6 else { return nil }
            node = 0
        default: return nil
        }
        let nodeCount = metadata.nodeCount
        for i in 0..<(bytes.count * 8) {
            if node >= nodeCount { break }
            let bit = Int(bytes[i >> 3] >> (7 - UInt8(i & 7))) & 1
            node = Self.record(data, node: node, bit: bit, recordSize: metadata.recordSize)
        }
        guard node > nodeCount else { return nil }
        var cursor = node - nodeCount + searchTreeSize
        guard cursor >= dataSectionStart, cursor < data.count else { return nil }
        return try? Self.decode(data, at: &cursor, base: dataSectionStart, depth: 0)
    }

    // MARK: - Address parsing

    static func parse(_ address: String) -> [UInt8]? {
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            return withUnsafeBytes(of: &v4) { Array($0) }
        }
        var v6 = in6_addr()
        // Drop a zone id such as "fe80::1%en0".
        let bare = address.split(separator: "%", maxSplits: 1).first.map(String.init) ?? address
        if inet_pton(AF_INET6, bare, &v6) == 1 {
            return withUnsafeBytes(of: &v6) { Array($0) }
        }
        return nil
    }

    // MARK: - Search tree

    private static func record(_ data: Data, node: Int, bit: Int, recordSize: Int) -> Int {
        let base = data.startIndex + node * recordSize / 4
        func b(_ offset: Int) -> Int { Int(data[base + offset]) }
        switch recordSize {
        case 24:
            let o = bit * 3
            return b(o) << 16 | b(o + 1) << 8 | b(o + 2)
        case 28:
            if bit == 0 {
                return (b(3) & 0xF0) << 20 | b(0) << 16 | b(1) << 8 | b(2)
            }
            return (b(3) & 0x0F) << 24 | b(4) << 16 | b(5) << 8 | b(6)
        default:
            let o = bit * 4
            return b(o) << 24 | b(o + 1) << 16 | b(o + 2) << 8 | b(o + 3)
        }
    }

    // MARK: - Data section

    /// Decodes one value at `cursor` (an offset from the start of the file),
    /// advancing it. `base` is the offset pointers are relative to.
    private static func decode(_ data: Data, at cursor: inout Int, base: Int, depth: Int) throws -> MMDBValue {
        guard depth < maxDepth else { throw MMDBError.corrupt("nesting too deep") }
        func byte(_ offset: Int) throws -> Int {
            guard offset >= 0, offset < data.count else { throw MMDBError.corrupt("read past end of file") }
            return Int(data[data.startIndex + offset])
        }
        func uint(_ offset: Int, _ length: Int) throws -> UInt64 {
            var v: UInt64 = 0
            for i in 0..<length { v = v << 8 | UInt64(try byte(offset + i)) }
            return v
        }

        let control = try byte(cursor)
        cursor += 1
        var type = control >> 5

        if type == 1 {
            let sizeBits = (control >> 3) & 0x3
            let low = control & 0x7
            let pointer: Int
            switch sizeBits {
            case 0: pointer = low << 8 | (try byte(cursor))
            case 1: pointer = (low << 16 | Int(try uint(cursor, 2))) + 2048
            case 2: pointer = (low << 24 | Int(try uint(cursor, 3))) + 526_336
            default: pointer = Int(try uint(cursor, 4))
            }
            cursor += sizeBits + 1
            var target = base + pointer
            return try decode(data, at: &target, base: base, depth: depth + 1)
        }

        if type == 0 {
            type = (try byte(cursor)) + 7
            cursor += 1
        }

        var size = control & 0x1F
        switch size {
        case 29: size = 29 + (try byte(cursor)); cursor += 1
        case 30: size = 285 + Int(try uint(cursor, 2)); cursor += 2
        case 31: size = 65_821 + Int(try uint(cursor, 3)); cursor += 3
        default: break
        }

        switch type {
        case 2: // UTF-8 string
            guard cursor + size <= data.count else { throw MMDBError.corrupt("string past end of file") }
            let start = data.startIndex + cursor
            cursor += size
            return .string(String(decoding: data[start..<start + size], as: UTF8.self))
        case 3: // double
            guard size == 8 else { throw MMDBError.corrupt("bad double size") }
            let bits = try uint(cursor, 8)
            cursor += 8
            return .double(Double(bitPattern: bits))
        case 4: // bytes
            guard cursor + size <= data.count else { throw MMDBError.corrupt("bytes past end of file") }
            let start = data.startIndex + cursor
            cursor += size
            return .bytes(Data(data[start..<start + size]))
        case 5, 6, 9: // uint16, uint32, uint64
            guard size <= 8 else { throw MMDBError.corrupt("bad unsigned integer size") }
            let v = try uint(cursor, size)
            cursor += size
            return .uint(v)
        case 10: // uint128: keep the low 64 bits, which is all any real field uses
            guard size <= 16 else { throw MMDBError.corrupt("bad uint128 size") }
            let skip = max(0, size - 8)
            let v = try uint(cursor + skip, size - skip)
            cursor += size
            return .uint(v)
        case 8: // int32
            guard size <= 4 else { throw MMDBError.corrupt("bad int32 size") }
            let raw = UInt32(truncatingIfNeeded: try uint(cursor, size))
            cursor += size
            return .int(Int64(Int32(bitPattern: raw)))
        case 7: // map
            var map: [String: MMDBValue] = [:]
            map.reserveCapacity(size)
            for _ in 0..<size {
                guard case .string(let key) = try decode(data, at: &cursor, base: base, depth: depth + 1) else {
                    throw MMDBError.corrupt("map key is not a string")
                }
                map[key] = try decode(data, at: &cursor, base: base, depth: depth + 1)
            }
            return .map(map)
        case 11: // array
            var array: [MMDBValue] = []
            array.reserveCapacity(min(size, 1024))
            for _ in 0..<size {
                array.append(try decode(data, at: &cursor, base: base, depth: depth + 1))
            }
            return .array(array)
        case 14: // boolean: the size field is the value
            return .bool(size != 0)
        case 15: // float
            guard size == 4 else { throw MMDBError.corrupt("bad float size") }
            let bits = UInt32(try uint(cursor, 4))
            cursor += 4
            return .double(Double(Float(bitPattern: bits)))
        default:
            throw MMDBError.corrupt("unknown data type \(type)")
        }
    }
}
