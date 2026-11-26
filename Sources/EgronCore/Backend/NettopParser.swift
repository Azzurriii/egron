import Foundation

/// One socket line of `nettop -L` output.
public struct SocketSample: Sendable, Hashable {
    public enum Family: String, Sendable { case tcp4, tcp6, udp4, udp6 }
    public var family: Family
    /// `nil` when the socket is not bound to a specific local address (`*`).
    public var localAddress: String?
    public var localPort: UInt16?
    /// `nil` for listening / unconnected sockets (`*`).
    public var remoteAddress: String?
    public var remotePort: UInt16?
    public var interface: String
    public var state: String
    /// Cumulative bytes since the socket was created.
    public var bytesIn: UInt64
    public var bytesOut: UInt64

    public var isTCP: Bool { family == .tcp4 || family == .tcp6 }
    public var isListening: Bool { state == "Listen" }
    /// Stable identity of the socket within its process for the lifetime of the connection.
    public var key: String {
        "\(family.rawValue) \(localAddress ?? "*"):\(localPort.map(String.init) ?? "*")<->\(remoteAddress ?? "*"):\(remotePort.map(String.init) ?? "*")"
    }
}

/// One process block of `nettop -L` output: the process line followed by its sockets.
public struct ProcessSample: Sendable, Hashable {
    public var name: String
    public var pid: Int32
    public var sockets: [SocketSample]
}

/// Parses the CSV that `nettop -L <n> -x -n -J interface,state,bytes_in,bytes_out` prints.
///
/// Each sample starts with a header line (first field empty), then for every process one line
/// `name.pid,,,in,out,` followed by its sockets, e.g.
/// `tcp4 192.168.1.2:51294<->17.57.145.140:5223,en0,Established,701563,202272,`.
public enum NettopParser {
    public static let arguments = ["-L", "0", "-s", "1", "-x", "-n", "-J", "interface,state,bytes_in,bytes_out"]

    public enum Line: Sendable, Hashable {
        case header
        case process(name: String, pid: Int32)
        case socket(SocketSample)
    }

    public static func parse(line: String) -> Line? {
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
        // Expected: first, interface, state, bytes_in, bytes_out, "" (trailing comma). The first field may itself
        // contain commas (process names), so index from the end.
        guard fields.count >= 6 else { return nil }
        let n = fields.count
        let first = fields[0..<(n - 5)].joined(separator: ",")
        if first.isEmpty { return fields[n - 5] == "interface" ? .header : nil }
        let interface = String(fields[n - 5]), state = String(fields[n - 4])
        let bytesIn = UInt64(fields[n - 3]) ?? 0, bytesOut = UInt64(fields[n - 2]) ?? 0

        if let space = first.firstIndex(of: " "), let family = SocketSample.Family(rawValue: String(first[..<space])) {
            let rest = first[first.index(after: space)...]
            guard let arrow = rest.range(of: "<->") else { return nil }
            let v6 = family == .tcp6 || family == .udp6
            let local = endpoint(rest[..<arrow.lowerBound], v6: v6)
            let remote = endpoint(rest[arrow.upperBound...], v6: v6)
            return .socket(SocketSample(family: family, localAddress: local.address, localPort: local.port,
                                        remoteAddress: remote.address, remotePort: remote.port,
                                        interface: interface, state: state, bytesIn: bytesIn, bytesOut: bytesOut))
        }
        // Process line: "name.pid". The name can contain dots and spaces; the pid is after the last dot.
        guard let dot = first.lastIndex(of: "."), let pid = Int32(first[first.index(after: dot)...]) else { return nil }
        return .process(name: String(first[..<dot]), pid: pid)
    }

    /// "192.168.1.2:443" (IPv4) or "2001:db8::1.443" / "fe80::1%en0.5353" (IPv6); "*" means unspecified.
    static func endpoint<S: StringProtocol>(_ text: S, v6: Bool) -> (address: String?, port: UInt16?) {
        guard let separator = text.lastIndex(of: v6 ? "." : ":") else { return (nil, nil) }
        var address = String(text[..<separator])
        let port = UInt16(text[text.index(after: separator)...])
        if let zone = address.firstIndex(of: "%") { address = String(address[..<zone]) }
        return (address == "*" || address.isEmpty ? nil : address, port)
    }

    /// Groups the lines of one sample into processes.
    public static func group(_ lines: [Line]) -> [ProcessSample] {
        var out: [ProcessSample] = []
        for line in lines {
            switch line {
            case .header: continue
            case .process(let name, let pid): out.append(ProcessSample(name: name, pid: pid, sockets: []))
            case .socket(let s): if !out.isEmpty { out[out.count - 1].sockets.append(s) }
            }
        }
        return out
    }
}
