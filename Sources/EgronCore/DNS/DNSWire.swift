import Foundation
import Network

/// The question of a DNS query, as the proxy needs it.
public struct DNSQuestion: Sendable, Hashable {
    public var id: UInt16
    public var name: String
    public var type: UInt16
    /// Where the question section ends, so a reply can copy it.
    public var end: Int

    public static let typeA: UInt16 = 1
    public static let typeAAAA: UInt16 = 28
}

/// Builds and rewrites DNS messages for the DNS proxy.
public enum DNSWire {
    public static let maxMessageSize = 65_535

    /// The question of a standard query with exactly one question, any record type.
    public static func question(in data: Data) -> DNSQuestion? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, bytes.count <= maxMessageSize else { return nil }
        let flags = UInt16(bytes[2]) << 8 | UInt16(bytes[3])
        guard flags & 0x8000 == 0, flags & 0x7800 == 0, (Int(bytes[4]) << 8 | Int(bytes[5])) == 1 else { return nil }
        var offset = 12
        var labels: [String] = []
        while true {
            guard offset < bytes.count else { return nil }
            let length = Int(bytes[offset])
            offset += 1
            if length == 0 { break }
            // A query's single question has nothing earlier to point to.
            guard length < 64, offset + length <= bytes.count, labels.count < 127 else { return nil }
            labels.append(String(decoding: bytes[offset..<offset + length], as: UTF8.self))
            offset += length
        }
        guard offset + 4 <= bytes.count else { return nil }
        let name = labels.joined(separator: ".")
        guard name.isEmpty || DomainName.isValid(name) else { return nil }
        return DNSQuestion(id: UInt16(bytes[0]) << 8 | UInt16(bytes[1]), name: DomainName.normalize(name),
                           type: UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1]), end: offset + 4)
    }

    /// `message` with its transaction ID replaced.
    public static func withID(_ id: UInt16, _ message: Data) -> Data {
        guard message.count >= 2 else { return message }
        var copy = Data(message)
        copy[copy.startIndex] = UInt8(id >> 8)
        copy[copy.startIndex + 1] = UInt8(id & 0xff)
        return copy
    }

    /// The transaction ID of a message.
    public static func id(of message: Data) -> UInt16? {
        guard message.count >= 2 else { return nil }
        return UInt16(message[message.startIndex]) << 8 | UInt16(message[message.startIndex + 1])
    }

    /// A reply to `query` with no records and the given response code (2: server failure).
    public static func failure(for query: Data, _ question: DNSQuestion, rcode: UInt8 = 2) -> Data {
        reply(to: query, question, rcode: rcode, records: [])
    }

    /// A reply to `query` that gives `addresses` of its record type (A or AAAA), for one minute. Any other type gets
    /// an empty answer.
    public static func answer(for query: Data, _ question: DNSQuestion, addresses: [String]) -> Data {
        let wanted = question.type == DNSQuestion.typeA ? 4 : question.type == DNSQuestion.typeAAAA ? 16 : 0
        let records = addresses.compactMap(IPAddress.init).filter { $0.bytes.count == wanted }.map(\.bytes)
        return reply(to: query, question, rcode: 0, records: records)
    }

    private static func reply(to query: Data, _ question: DNSQuestion, rcode: UInt8, records: [[UInt8]]) -> Data {
        let q = [UInt8](query)
        // QR, opcode 0, RD copied from the query, RA.
        var out: [UInt8] = [q[0], q[1], 0x80 | (q[2] & 0x01), 0x80 | (rcode & 0x0f), 0, 1, 0, UInt8(records.count), 0, 0, 0, 0]
        out += q[12..<question.end]
        for rdata in records {
            // Name: pointer to the question at offset 12; class IN; TTL 60.
            out += [0xc0, 0x0c, UInt8(question.type >> 8), UInt8(question.type & 0xff), 0, 1, 0, 0, 0, 60, 0, UInt8(rdata.count)]
            out += rdata
        }
        return Data(out)
    }

    /// Whether `response` answers `question`: same ID, a response, and the same question name.
    public static func isResponse(_ response: Data, to question: DNSQuestion) -> Bool {
        let bytes = [UInt8](response)
        guard bytes.count >= 12, id(of: response) == question.id, bytes[2] & 0x80 != 0 else { return false }
        // A response without a question section (some servers send one for errors) is still the reply.
        if bytes[4] == 0 && bytes[5] == 0 { return true }
        var offset = 12
        var labels: [String] = []
        while offset < bytes.count {
            let length = Int(bytes[offset])
            offset += 1
            if length == 0 { return DomainName.normalize(labels.joined(separator: ".")) == question.name }
            guard length < 64, offset + length <= bytes.count else { return false }
            labels.append(String(decoding: bytes[offset..<offset + length], as: UTF8.self))
            offset += length
        }
        return false
    }

    /// The largest reply the sender of `query` accepts over UDP: 512 bytes, or the size its EDNS record advertises.
    public static func udpLimit(of query: Data, _ question: DNSQuestion) -> Int {
        let q = [UInt8](query)
        let additional = Int(q[10]) << 8 | Int(q[11])
        // The OPT record: root name, type 41, and the size in its class field.
        guard additional > 0, question.end + 5 <= q.count, q[question.end] == 0,
              (Int(q[question.end + 1]) << 8 | Int(q[question.end + 2])) == 41 else { return 512 }
        return max(512, Int(q[question.end + 3]) << 8 | Int(q[question.end + 4]))
    }

    /// `response`, or when it is larger than the sender accepts over UDP, an empty reply marked truncated, so the
    /// sender asks again over TCP.
    public static func fittingUDP(_ response: Data, query: Data, _ question: DNSQuestion) -> Data {
        guard response.count > udpLimit(of: query, question), response.count >= 12 else { return response }
        let r = [UInt8](response), q = [UInt8](query)
        var out: [UInt8] = [r[0], r[1], r[2] | 0x02, r[3], 0, 1, 0, 0, 0, 0, 0, 0]
        out += q[12..<question.end]
        return Data(out)
    }

    /// Adds the two-byte length that DNS over TCP and TLS put before each message.
    public static func framed(_ message: Data) -> Data {
        var out = Data([UInt8(message.count >> 8 & 0xff), UInt8(message.count & 0xff)])
        out.append(message)
        return out
    }
}

/// Splits a DNS over TCP or TLS byte stream into messages.
public struct DNSStreamFramer: Sendable {
    private var buffer = Data()

    public init() {}

    /// Adds received bytes and returns every message now complete.
    public mutating func append(_ bytes: Data) -> [Data] {
        buffer.append(bytes)
        var messages: [Data] = []
        while buffer.count >= 2 {
            let start = buffer.startIndex
            let length = Int(buffer[start]) << 8 | Int(buffer[start + 1])
            guard buffer.count >= 2 + length else { break }
            messages.append(Data(buffer[start + 2..<start + 2 + length]))
            buffer = Data(buffer[(start + 2 + length)...])
        }
        return messages
    }
}

/// DNS over HTTPS wire format (RFC 8484).
public enum DNSOverHTTPS {
    public static let mediaType = "application/dns-message"

    /// A POST of `query` to `url`. The ID is set to 0, as the RFC recommends; the reply gets the original back.
    public static func request(_ query: Data, to url: URL, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue(mediaType, forHTTPHeaderField: "Content-Type")
        request.setValue(mediaType, forHTTPHeaderField: "Accept")
        request.httpBody = DNSWire.withID(0, query)
        return request
    }

    /// The DNS message in a server's reply, with `id` restored, or why there is none.
    public static func response(_ body: Data, _ response: URLResponse?, id: UInt16) -> Result<Data, DNSUpstreamError> {
        guard let http = response as? HTTPURLResponse else { return .failure(.badResponse) }
        guard http.statusCode == 200 else { return .failure(.httpStatus(http.statusCode)) }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").split(separator: ";").first?
            .trimmingCharacters(in: .whitespaces).lowercased()
        guard type == mediaType, body.count >= 12, body.count <= DNSWire.maxMessageSize else { return .failure(.badResponse) }
        return .success(DNSWire.withID(id, body))
    }
}

/// Why the encrypted DNS server did not answer.
public enum DNSUpstreamError: Error, Sendable, Hashable, CustomStringConvertible {
    case unreachable(String)
    case timedOut
    case httpStatus(Int)
    case badResponse
    /// The client was closed: the server changed or encrypted DNS was turned off.
    case stopped
    /// Too many lookups already wait for the server.
    case busy

    public var description: String {
        switch self {
        case .unreachable(let reason): reason
        case .timedOut: "The server did not answer in time"
        case .httpStatus(let code): "The server answered with HTTP status \(code)"
        case .badResponse: "The server’s answer was not a DNS message"
        case .stopped: "Stopped"
        case .busy: "Too many lookups waiting"
        }
    }

    /// A connection to the server that failed, said plainly instead of in the system's own error text.
    public init(_ error: NWError) {
        self = switch error {
        case .posix(.ETIMEDOUT): .timedOut
        case .posix(.ECONNREFUSED): .unreachable("The server refused the connection")
        case .posix(.ECONNRESET), .posix(.EPIPE), .posix(.ENOTCONN): .unreachable("The server closed the connection")
        case .posix(.ENETDOWN), .posix(.ENETUNREACH): .unreachable("No network connection")
        case .tls: .unreachable("The server’s secure connection could not be verified")
        default: .unreachable("The server could not be reached")
        }
    }

    /// A DNS over HTTPS request that failed, said the same way.
    public init(_ error: URLError) {
        self = switch error.code {
        case .timedOut: .timedOut
        case .cannotConnectToHost: .unreachable("The server refused the connection")
        case .networkConnectionLost: .unreachable("The server closed the connection")
        case .notConnectedToInternet: .unreachable("No network connection")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
            .unreachable("The server’s secure connection could not be verified")
        case .cancelled: .stopped
        default: .unreachable("The server could not be reached")
        }
    }
}
