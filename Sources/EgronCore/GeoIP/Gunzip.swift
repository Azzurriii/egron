import Foundation
import Compression

/// Streams a gzip file (RFC 1952) to disk without holding either side in memory. One member only, which is what
/// database publishers ship.
public enum Gunzip {
    public enum Failure: Error, Equatable, Sendable {
        case notGzip
        case truncated
        case sizeMismatch(expected: UInt32, actual: UInt64)
    }

    /// Decompresses `source` into `destination`, replacing it. Returns the number of bytes written.
    @discardableResult
    public static func decompress(_ source: URL, to destination: URL, chunkSize: Int = 1 << 20) throws -> UInt64 {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let total = try input.seekToEnd()
        try input.seek(toOffset: 0)

        let header = try headerLength(input.read(upToCount: Int(min(total, 64 * 1024))) ?? Data())
        // The trailer is CRC-32 and the uncompressed size modulo 2^32, little endian.
        guard total >= UInt64(header) + 8 else { throw Failure.truncated }
        try input.seek(toOffset: total - 4)
        let sizeBytes = try input.read(upToCount: 4) ?? Data()
        guard sizeBytes.count == 4 else { throw Failure.truncated }
        let expected = sizeBytes.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }

        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try output.truncate(atOffset: 0)

        var written: UInt64 = 0
        var writeError: Error?
        let filter = try OutputFilter(.decompress, using: .zlib) { data in
            guard let data, writeError == nil else { return }
            do { try output.write(contentsOf: data); written += UInt64(data.count) } catch { writeError = error }
        }
        try input.seek(toOffset: UInt64(header))
        var remaining = total - UInt64(header) - 8
        while remaining > 0 {
            let chunk = try input.read(upToCount: Int(min(UInt64(chunkSize), remaining))) ?? Data()
            guard !chunk.isEmpty else { throw Failure.truncated }
            remaining -= UInt64(chunk.count)
            try filter.write(chunk)
            if let writeError { throw writeError }
        }
        try filter.finalize()
        if let writeError { throw writeError }
        guard UInt32(truncatingIfNeeded: written) == expected else { throw Failure.sizeMismatch(expected: expected, actual: written) }
        return written
    }

    /// Length of the member header, or `notGzip`. Needs the file's first bytes (the header is rarely over a few hundred).
    static func headerLength(_ d: Data) throws -> Int {
        let b = [UInt8](d)
        guard b.count >= 10, b[0] == 0x1F, b[1] == 0x8B, b[2] == 8 else { throw Failure.notGzip }
        let flags = b[3]
        var i = 10
        if flags & 0x04 != 0 { // FEXTRA
            guard b.count >= i + 2 else { throw Failure.truncated }
            i += 2 + (Int(b[i]) | (Int(b[i + 1]) << 8))
        }
        for flag: UInt8 in [0x08, 0x10] where flags & flag != 0 { // FNAME, FCOMMENT: zero-terminated
            guard let end = b[min(i, b.count)...].firstIndex(of: 0) else { throw Failure.truncated }
            i = end + 1
        }
        if flags & 0x02 != 0 { i += 2 } // FHCRC
        guard i <= b.count else { throw Failure.truncated }
        return i
    }
}
