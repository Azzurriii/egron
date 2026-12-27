import Foundation
import Security

public struct InternetAccessPolicy: Sendable {
    public struct Explanation: Sendable {
        public let purpose: String
        public let consequences: String?
    }

    private struct File: Decodable {
        let Connections: [Entry]
    }

    private struct Entry: Decodable, Sendable {
        let Host: String?
        let Port: String?
        let NetworkProtocol: String?
        let IsIncoming: Bool?
        let Purpose: String
        let DenyConsequences: String?
    }

    static let limit = 256 * 1024
    private let entries: [Entry]
    private let translations: [String: String]

    init?(data: Data, translations: [String: String] = [:]) {
        guard data.count <= Self.limit,
              let file = try? PropertyListDecoder().decode(File.self, from: data),
              file.Connections.count <= 256 else { return nil }
        entries = file.Connections
        self.translations = translations
    }

    private func plain(_ key: String) -> String {
        let value = translations[key] ?? key
        return String(String.UnicodeScalarView(value.unicodeScalars.prefix(512).filter {
            !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format
        })).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func match(_ endpoint: Endpoint, direction: TrafficDirection) -> Explanation? {
        let host = DomainName.normalize(endpoint.displayHost)
        var best = (0, 0, 0)
        var result: Explanation?
        for entry in entries {
            guard (entry.IsIncoming ?? false) == (direction == .incoming) else { continue }
            let proto = entry.NetworkProtocol?.lowercased() ?? "*"
            guard proto == "*" || proto == endpoint.transport.wireProtocol.rawValue else { continue }
            let port = entry.Port ?? "*"
            guard port == "*" || port.split(separator: ",").contains(where: {
                UInt16($0.trimmingCharacters(in: .whitespaces)) == endpoint.port
            }) else { continue }
            for raw in (entry.Host ?? "*").split(separator: ",") {
                let pattern = DomainName.normalize(String(raw))
                let rank: Int
                if pattern == "*" { rank = 1 }
                else if pattern.hasPrefix("*."), host.hasSuffix(pattern.dropFirst()), host.count >= pattern.count { rank = 2 }
                else if pattern == host { rank = 3 }
                else { continue }
                let score = (rank, pattern.count, (proto == "*" ? 0 : 1) + (port == "*" ? 0 : 1))
                guard score > best else { continue }
                let purpose = plain(entry.Purpose)
                guard !purpose.isEmpty else { continue }
                best = score
                result = Explanation(purpose: purpose, consequences: entry.DenyConsequences.map(plain))
            }
        }
        return result
    }
}

/// Only the app calls this actor. Validate sealed resources offline, away from the alert's main actor.
public actor DeveloperPolicies {
    public static let shared = DeveloperPolicies()
    private var cache: [URL: (hash: String, modified: Date, policy: InternetAccessPolicy)] = [:]

    public func explanation(app: AppIdentity, endpoint: Endpoint, direction: TrafficDirection) -> InternetAccessPolicy.Explanation? {
        guard !Task.isCancelled, app.signing.isVerified, let hash = app.signing.cdhash, !hash.isEmpty,
              app.path.hasPrefix("/"), AppIdentityResolver.codeHash(executablePath: app.path) == hash else { return nil }
        var root = URL(fileURLWithPath: app.path).deletingLastPathComponent()
        while root.path != "/" {
            defer { root.deleteLastPathComponent() }
            guard ["app", "xpc", "appex", "bundle", "systemextension"].contains(root.pathExtension),
                  let bundle = Bundle(url: root),
                  let url = bundle.url(forResource: "InternetAccessPolicy", withExtension: "plist"),
                  let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
            let owner = AppIdentityResolver.codeSigning(for: root, fallback: root, offline: true)
            guard owner.kind == app.signing.kind, owner.teamID == app.signing.teamID,
                  let ownerHash = owner.cdhash else { continue }
            if let hit = cache[url], hit.hash == ownerHash, hit.modified == modified {
                if let match = hit.policy.match(endpoint, direction: direction) { return match }
                continue
            }
            guard let data = read(url, under: root) else { continue }
            var strings: [String: String] = [:]
            if let table = bundle.url(forResource: "InternetAccessPolicy", withExtension: "strings"),
               let bytes = read(table, under: root) {
                strings = (try? PropertyListDecoder().decode([String: String].self, from: bytes)) ?? [:]
            }
            var code: SecStaticCode?
            guard SecStaticCodeCreateWithPath(root as CFURL, [], &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, .noNetworkAccess, nil) == errSecSuccess,
                  let policy = InternetAccessPolicy(data: data, translations: strings) else { continue }
            if cache.count >= 64 { cache.removeAll() }
            cache[url] = (ownerHash, modified, policy)
            if let match = policy.match(endpoint, direction: direction) { return match }
        }
        return nil
    }

    private func read(_ url: URL, under bundle: URL) -> Data? {
        guard url.resolvingSymlinksInPath().path.hasPrefix(bundle.resolvingSymlinksInPath().path + "/"),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size <= InternetAccessPolicy.limit,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        return try? file.read(upToCount: InternetAccessPolicy.limit + 1)
    }
}
