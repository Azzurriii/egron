import Foundation

/// A host-name hint only. Never used as a server identity or for matching rules.
public struct ServiceCatalog: Sendable {
    public struct Service: Decodable, Sendable {
        public let name: String
        public let company: String
        public let category: String
    }

    private let domains: [String: Service]

    public static let bundled: Self = {
        var url = Bundle.main.url(forResource: "services", withExtension: "json")
        // Swift package tools and tests run without an app resource bundle.
        if url == nil, Bundle.main.bundleURL.pathExtension != "app" {
            url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../../Resources/Domains/services.json").standardizedFileURL
        }
        let data = url.flatMap { try? Data(contentsOf: $0) }
        return Self(domains: data.flatMap { try? JSONDecoder().decode([String: Service].self, from: $0) } ?? [:])
    }()

    public func lookup(_ host: String?) -> Service? {
        guard let host, host.utf8.count <= 254 else { return nil }
        var suffix = DomainName.normalize(host)[...]
        guard !suffix.hasPrefix("."), !suffix.contains("..") else { return nil }
        while let dot = suffix.firstIndex(of: ".") {
            if let service = domains[String(suffix)] { return service }
            suffix = suffix[suffix.index(after: dot)...]
        }
        return nil
    }
}

extension Endpoint {
    public var service: ServiceCatalog.Service? { ServiceCatalog.bundled.lookup(host) }
}
