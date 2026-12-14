import Foundation

/// The encrypted DNS service the user picked.
public enum EncryptedDNSProvider: String, Sendable, Codable, CaseIterable, Hashable, Identifiable {
    case quad9, cloudflare, google, nextDNS, custom

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .quad9: "Quad9"
        case .cloudflare: "Cloudflare"
        case .google: "Google Public DNS"
        case .nextDNS: "NextDNS"
        case .custom: "Custom"
        }
    }

    /// The protocols the server offers. Cloudflare and Google do not serve DNS over QUIC.
    public var transports: [EncryptedDNSTransport] {
        switch self {
        case .cloudflare, .google: [.https, .tls]
        case .quad9, .nextDNS, .custom: EncryptedDNSTransport.allCases
        }
    }
}

/// How lookups travel to the encrypted DNS server.
public enum EncryptedDNSTransport: String, Sendable, Codable, CaseIterable, Hashable, Identifiable {
    /// DNS over HTTPS (RFC 8484), port 443.
    case https
    /// DNS over TLS (RFC 7858), TCP port 853.
    case tls
    /// DNS over QUIC (RFC 9250), UDP port 853.
    case quic

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .https: "DNS over HTTPS"
        case .tls: "DNS over TLS"
        case .quic: "DNS over QUIC"
        }
    }
}

/// What happens to a lookup when the encrypted DNS server cannot be reached.
public enum EncryptedDNSFallback: String, Sendable, Codable, CaseIterable, Hashable, Identifiable {
    /// The lookup fails. Nothing goes out unencrypted.
    case failLookups
    /// The lookup goes to the network's DNS server, unencrypted.
    case useNetworkDNS

    public var id: String { rawValue }
    public var title: String { self == .failLookups ? "Fail the lookup" : "Use the network’s DNS" }
}

/// The user's encrypted DNS choices, part of `AppSettings`.
public struct EncryptedDNSSettings: Sendable, Codable, Hashable {
    public var enabled: Bool = false
    public var provider: EncryptedDNSProvider = .quad9
    public var transport: EncryptedDNSTransport = .https
    /// The NextDNS configuration ID ("abc123").
    public var nextDNSProfile: String = ""
    /// Custom DNS over HTTPS: the full `https://` URL of the server.
    public var customURL: String = ""
    /// Custom DNS over TLS or QUIC: the server name its certificate is issued to.
    public var customServerName: String = ""
    /// Custom server: its addresses, so the proxy never has to look up the server's own name.
    public var customAddresses: [String] = []
    public var fallback: EncryptedDNSFallback = .failLookups

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, provider, transport, nextDNSProfile, customURL, customServerName, customAddresses, fallback
    }

    /// Tolerant decoding: keys added later, or values a later version wrote, fall back to their defaults.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        provider = (try? c.decodeIfPresent(EncryptedDNSProvider.self, forKey: .provider)) ?? provider
        transport = (try? c.decodeIfPresent(EncryptedDNSTransport.self, forKey: .transport)) ?? transport
        nextDNSProfile = try c.decodeIfPresent(String.self, forKey: .nextDNSProfile) ?? nextDNSProfile
        customURL = try c.decodeIfPresent(String.self, forKey: .customURL) ?? customURL
        customServerName = try c.decodeIfPresent(String.self, forKey: .customServerName) ?? customServerName
        customAddresses = try c.decodeIfPresent([String].self, forKey: .customAddresses) ?? customAddresses
        fallback = (try? c.decodeIfPresent(EncryptedDNSFallback.self, forKey: .fallback)) ?? fallback
    }

    /// The server these choices name, or why they do not name a usable one.
    public func upstream() -> Result<DNSUpstream, EncryptedDNSError> {
        let addresses: [String]
        let host: String
        var path = "/dns-query"
        guard provider.transports.contains(transport) else { return .failure(.unsupportedTransport) }
        switch provider {
        case .quad9:
            host = "dns.quad9.net"
            addresses = ["9.9.9.9", "149.112.112.112", "2620:fe::fe", "2620:fe::9"]
        case .cloudflare:
            host = transport == .https ? "cloudflare-dns.com" : "one.one.one.one"
            addresses = ["1.1.1.1", "1.0.0.1", "2606:4700:4700::1111", "2606:4700:4700::1001"]
        case .google:
            host = "dns.google"
            addresses = ["8.8.8.8", "8.8.4.4", "2001:4860:4860::8888", "2001:4860:4860::8844"]
        case .nextDNS:
            let profile = nextDNSProfile.trimmingCharacters(in: .whitespaces).lowercased()
            guard !profile.isEmpty, profile.count <= 32, profile.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) })
            else { return .failure(.invalidNextDNSProfile) }
            host = transport == .https ? "dns.nextdns.io" : "\(profile).dns.nextdns.io"
            path = "/\(profile)"
            addresses = ["45.90.28.0", "45.90.30.0", "2a07:a8c0::", "2a07:a8c1::"]
        case .custom:
            let parsed = customAddresses.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let valid = parsed.compactMap { IPAddress($0)?.description }
            guard !valid.isEmpty, valid.count == parsed.count else { return .failure(.invalidAddresses) }
            addresses = valid
            switch transport {
            case .https:
                guard let url = URL(string: customURL.trimmingCharacters(in: .whitespaces)), url.scheme?.lowercased() == "https",
                      let urlHost = url.host(percentEncoded: false), DomainName.isValid(urlHost), IPAddress(urlHost) == nil,
                      url.port == nil || url.port == 443, url.user == nil, url.query == nil, url.fragment == nil
                else { return .failure(.invalidURL) }
                host = DomainName.normalize(urlHost)
                path = url.path(percentEncoded: true).isEmpty ? "/" : url.path(percentEncoded: true)
                // What the extension accepts (`DNSUpstream.init(from:)`).
                guard path.count <= 256, DNSUpstream.isPercentEncodedPath(path) else { return .failure(.invalidURL) }
            case .tls, .quic:
                let name = DomainName.normalize(customServerName)
                guard DomainName.isValid(name), IPAddress(name) == nil else { return .failure(.invalidServerName) }
                host = name
            }
        }
        return .success(DNSUpstream(transport: transport, host: host, path: transport == .https ? path : nil, addresses: addresses))
    }
}

/// Why encrypted DNS settings cannot be used.
public enum EncryptedDNSError: Error, Sendable, Hashable, CustomStringConvertible {
    case invalidNextDNSProfile, invalidURL, invalidServerName, invalidAddresses, unsupportedTransport

    public var description: String {
        switch self {
        case .invalidNextDNSProfile: "Enter the ID of your NextDNS configuration"
        case .invalidURL: "Enter the server’s https URL"
        case .invalidServerName: "Enter the server’s name"
        case .invalidAddresses: "Enter the server’s IP addresses"
        case .unsupportedTransport: "This server doesn’t offer this protocol"
        }
    }
}

/// One encrypted DNS server, ready to connect to: what the filter extension receives.
public struct DNSUpstream: Sendable, Codable, Hashable {
    public var transport: EncryptedDNSTransport
    /// The name the TLS certificate must be issued to, and the HTTP host for DNS over HTTPS.
    public var host: String
    /// The URL path for DNS over HTTPS; `nil` for DNS over TLS and QUIC.
    public var path: String?
    /// DNS over TLS and QUIC connect to these. DNS over HTTPS looks the server's name up through the server itself,
    /// reached at these. Either way the server's name never goes out unencrypted. The proxy also answers other apps'
    /// lookups of `host` with them.
    public var addresses: [String]

    public init(transport: EncryptedDNSTransport, host: String, path: String?, addresses: [String]) {
        self.transport = transport; self.host = host; self.path = path; self.addresses = addresses
    }

    public var port: UInt16 { transport == .https ? 443 : 853 }

    /// The DNS over HTTPS endpoint.
    public var url: URL? {
        guard transport == .https, let path, Self.isPercentEncodedPath(path) else { return nil }
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = host; parts.percentEncodedPath = path
        return parts.url
    }

    /// Whether `path` holds only URL path characters and `%HH` escapes. `URLComponents` traps on anything else.
    static func isPercentEncodedPath(_ path: String) -> Bool {
        let scalars = Array(path.unicodeScalars)
        var i = 0
        while i < scalars.count {
            if scalars[i] == "%" {
                guard i + 2 < scalars.count, scalars[i + 1].properties.isASCIIHexDigit, scalars[i + 2].properties.isASCIIHexDigit
                else { return false }
                i += 3
            } else {
                guard scalars[i].isASCII, CharacterSet.urlPathAllowed.contains(scalars[i]) else { return false }
                i += 1
            }
        }
        return true
    }

    private enum CodingKeys: String, CodingKey { case transport, host, path, addresses }

    /// Validated: this crosses the XPC boundary into the filter extension.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        transport = try c.decode(EncryptedDNSTransport.self, forKey: .transport)
        host = try c.decode(String.self, forKey: .host)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        addresses = try c.decode([String].self, forKey: .addresses)
        let addressesValid = !addresses.isEmpty && addresses.count <= 16 && addresses.allSatisfy { IPAddress($0) != nil }
        let pathValid = transport != .https ? path == nil
            : path.map { $0.hasPrefix("/") && $0.count <= 256 && !$0.contains("?") && !$0.contains("#") } ?? false
        guard DomainName.isValid(host), IPAddress(host) == nil, addressesValid, pathValid, transport != .https || url != nil else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid DNS server"))
        }
    }
}

/// What the filter extension's DNS proxy applies. The app builds it from `EncryptedDNSSettings` and the active
/// profile; the extension keeps the last one it received.
public struct EncryptedDNSConfiguration: Sendable, Codable, Hashable {
    /// `nil` turns the proxy into a plain pass-through: it only runs while the app is switching it off.
    public var upstream: DNSUpstream?
    public var fallback: EncryptedDNSFallback
    /// Names (and everything under them) whose lookups go to the network's DNS server: the active profile's exceptions.
    public var exceptions: [String]
    /// Every lookup goes to the network's DNS server until then (signing in to hotel and airport Wi-Fi).
    public var networkDNSUntil: Date?

    public init(upstream: DNSUpstream?, fallback: EncryptedDNSFallback = .failLookups, exceptions: [String] = [], networkDNSUntil: Date? = nil) {
        self.upstream = upstream; self.fallback = fallback; self.exceptions = exceptions; self.networkDNSUntil = networkDNSUntil
    }

    /// The most exceptions the extension accepts.
    public static let maxExceptions = 1_000

    private enum CodingKeys: String, CodingKey { case upstream, fallback, exceptions, networkDNSUntil }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        upstream = try c.decodeIfPresent(DNSUpstream.self, forKey: .upstream)
        fallback = (try? c.decodeIfPresent(EncryptedDNSFallback.self, forKey: .fallback)) ?? .failLookups
        exceptions = try c.decodeIfPresent([String].self, forKey: .exceptions) ?? []
        networkDNSUntil = try c.decodeIfPresent(Date.self, forKey: .networkDNSUntil)
        guard exceptions.count <= Self.maxExceptions, exceptions.allSatisfy(DomainName.isValid) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid DNS exception"))
        }
        exceptions = exceptions.map(DomainName.normalize)
    }

    /// Where one lookup goes.
    public enum Route: Sendable, Hashable {
        /// To the encrypted DNS server.
        case encrypted(DNSUpstream)
        /// Unencrypted to the DNS server the lookup was sent to.
        case network
        /// Answered by the proxy: a lookup of the encrypted server's own name.
        case server(addresses: [String])
    }

    /// Names a public resolver cannot know, which only the network's DNS server answers: single labels and the
    /// special-use local zones, private reverse zones included.
    public static let localZones = [
        "local", "lan", "home", "internal", "home.arpa", "localdomain",
        "10.in-addr.arpa", "168.192.in-addr.arpa", "254.169.in-addr.arpa", "d.f.ip6.arpa", "8.e.f.ip6.arpa",
    ] + (16...31).map { "\($0).172.in-addr.arpa" }

    public func route(for name: String, at now: Date) -> Route {
        let name = DomainName.normalize(name)
        guard let upstream else { return .network }
        if name == upstream.host { return .server(addresses: upstream.addresses) }
        if let until = networkDNSUntil, now < until { return .network }
        if !name.contains(".") || Self.localZones.contains(where: { DomainName.matches(host: name, domain: $0) })
            || exceptions.contains(where: { DomainName.matches(host: name, domain: $0) }) { return .network }
        return .encrypted(upstream)
    }
}

/// Which connections an answer the DNS proxy relayed may name, following `HostNameCache`'s scopes.
public enum DNSEvidence {
    /// - Parameters:
    ///   - fromEncryptedServer: The answer came from the encrypted server the user chose.
    ///   - app: The process that sent the lookup; `nil` when it could not be identified.
    /// - Returns: `nil` when the answer must not be recorded; `.some(nil)` when it counts for every process (the
    ///   chosen server, or the system resolver); `.some(id)` when it counts only for that process.
    public static func scope(fromEncryptedServer: Bool, app: AppIdentity?) -> String?? {
        if fromEncryptedServer { return .some(nil) }
        guard let app else { return nil }
        return app.isSystemResolver ? .some(nil) : .some(app.id)
    }

    /// The addresses `response` gives for `question`, when it is the reply to it.
    public static func answer(in response: Data, to question: DNSQuestion?) -> DNSAnswer? {
        guard let question, DNSWire.isResponse(response, to: question),
              let answer = DNSMessage.answers(in: response), answer.name == question.name else { return nil }
        return answer
    }
}

extension AppIdentity {
    /// mDNSResponder, the system resolver, whose answers count for every process.
    public var isSystemResolver: Bool { path == "/usr/sbin/mDNSResponder" && signing.kind == .appleSystem }
}

/// Remembers that the encrypted server stopped answering, so lookups allowed to use the network's DNS stop waiting
/// for it. One lookup at a time keeps trying the server meanwhile, and its answer ends the outage.
public struct EncryptedDNSOutage: Sendable {
    public static let window: TimeInterval = 30
    private var until: Date?
    private var probing = false

    public init() {}

    public func isDown(at now: Date) -> Bool { until.map { now < $0 } ?? false }

    /// Records the result of a lookup sent to the server.
    public mutating func record(_ result: Result<Data, DNSUpstreamError>, at now: Date) {
        switch result {
        case .success: until = nil
        case .failure(.timedOut), .failure(.unreachable): until = now.addingTimeInterval(Self.window)
        // A server that answers, even with an error, is not down; nor is one whose client was closed or busy.
        case .failure(.httpStatus), .failure(.badResponse), .failure(.stopped), .failure(.busy): break
        }
    }

    /// While the server is down: whether this lookup should also go to it, to notice when it is back.
    public mutating func startProbe() -> Bool {
        guard !probing else { return false }
        probing = true
        return true
    }

    public mutating func endProbe(_ result: Result<Data, DNSUpstreamError>, at now: Date) {
        probing = false
        record(result, at: now)
    }
}

/// What the app shows for encrypted DNS.
public enum EncryptedDNSStatus: Sendable, Codable, Hashable {
    case off
    /// Turned on, and no lookup has been answered through the encrypted server yet.
    case starting
    /// The last lookup sent to the encrypted server was answered.
    case encrypted
    /// The last lookup sent to the encrypted server failed.
    case failing(String)
    /// Lookups go to the network's DNS server for a while, at the user's request.
    case usingNetworkDNS(until: Date)
    case unavailable(String)

    public var text: String {
        switch self {
        case .off: "Off"
        case .starting: "Waiting for the first lookup"
        case .encrypted: "Encrypted"
        case .failing(let reason): "Failing: \(reason)"
        case .usingNetworkDNS: "Using the network’s DNS"
        case .unavailable(let reason): "Unavailable: \(reason)"
        }
    }
}
