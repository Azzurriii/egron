import Foundation

public enum TrackerCategory: String, Sendable, Codable, Hashable, CaseIterable {
    case analytics, advertising, crashReporting, location, messaging

    public var title: String {
        switch self {
        case .analytics: "Analytics"
        case .advertising: "Advertising"
        case .crashReporting: "Crash reporting"
        case .location: "Location"
        case .messaging: "Messaging"
        }
    }
}

/// The known trackers bundled with Egron (`Resources/Trackers/trackers.json`, derived from the Exodus Privacy tracker
/// database), with the company each belongs to.
///
/// Every domain covers itself and its subdomains. The built-in "Known Trackers" blocklist holds the `domains` of every
/// tracker apps do not need. Two kinds of domain are only reported:
/// * a tracker marked `isNeeded` (push notifications, opening shared links) is never blocked by Egron;
/// * `offListDomains` also serve the company's own sign-in, dashboard or website, so they stay off the list, but the
///   Trackers report's switch can still block them for one app.
/// The list never holds sign-in, update, payment or AI service hosts (`TrackerListTests`).
public struct TrackerCatalog: Sendable {
    public struct Tracker: Sendable, Hashable, Identifiable {
        public var name: String
        public var company: String
        public var category: TrackerCategory
        /// Domains on the Known Trackers list (unless the tracker `isNeeded`).
        public var domains: [String]
        /// Domains that also serve the company's own sign-in, dashboard or website: reported, never on the list.
        public var offListDomains: [String]
        /// Apps need this service to do what the user asked (push notifications, opening shared links).
        public var isNeeded: Bool

        public var id: String { "\(company)|\(name)" }

        public init(name: String, company: String, category: TrackerCategory, domains: [String], offListDomains: [String] = [],
                    isNeeded: Bool = false) {
            self.name = name; self.company = company; self.category = category
            self.domains = domains.map(DomainName.normalize); self.offListDomains = offListDomains.map(DomainName.normalize)
            self.isNeeded = isNeeded
        }

        /// Whether the Known Trackers list blocks `domain`, one of this tracker's.
        public func isListed(_ domain: String) -> Bool { !isNeeded && domains.contains(domain) }
    }

    /// A host that belongs to a tracker, and the catalog domain it falls under.
    public struct Match: Sendable, Hashable {
        public var tracker: Tracker
        public var domain: String
    }

    /// The built-in blocklist's id, the same on every Mac.
    public static let listID = UUID(uuidString: "7AC4E125-0000-4000-8000-00000000B10C")!
    public static let listName = "Known Trackers"
    public static let listSummary = "Analytics, advertising, crash reporting and location trackers known to the Exodus Privacy database, built into Egron and updated with it. Sign-in, update, payment and AI services are never on it, and trackers apps need to work for you (such as push notifications) are left out."

    /// Raised when the bundled file changes, so an installed list is refreshed once after an update.
    public let version: Int
    public let trackers: [Tracker]
    private let byDomain: [String: Int]

    public static let empty = TrackerCatalog(version: 0, trackers: [])

    public init(version: Int, trackers: [Tracker]) {
        self.version = version
        self.trackers = trackers
        var index: [String: Int] = [:]
        for (i, t) in trackers.enumerated() { for d in t.domains + t.offListDomains where index[d] == nil { index[d] = i } }
        byDomain = index
    }

    public init(data: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: data)
        self.init(version: file.version, trackers: file.companies.flatMap { company in
            company.trackers.map { Tracker(name: $0.name, company: company.name, category: $0.category, domains: $0.domains ?? [],
                                           offListDomains: $0.offListDomains ?? [], isNeeded: $0.needed ?? false) }
        })
    }

    public init(url: URL) throws { try self.init(data: Data(contentsOf: url)) }

    public var isEmpty: Bool { trackers.isEmpty }

    /// The tracker `host` belongs to, by its longest matching catalog domain.
    public func match(host: String?) -> Match? {
        guard let host, !host.isEmpty, IPAddress(host) == nil else { return nil }
        var labels = DomainName.normalize(host).split(separator: ".")
        while labels.count >= 2 {
            let candidate = labels.joined(separator: ".")
            if let i = byDomain[candidate] { return Match(tracker: trackers[i], domain: candidate) }
            labels.removeFirst()
        }
        return nil
    }

    /// The built-in list's entries: every listed domain of a tracker apps do not need, with its subdomains.
    public var blocklistEntries: [BlocklistEntry] {
        var seen = Set<String>()
        return trackers.filter { !$0.isNeeded }.flatMap(\.domains).compactMap { d in
            seen.insert(d).inserted ? BlocklistEntry("*." + d) : nil
        }
    }

    public func makeList(enabled: Bool, updatedAt: Date, sortOrder: Int) -> Blocklist {
        Blocklist(id: Self.listID, name: Self.listName, summary: Self.listSummary, source: .builtIn(version: version),
                  isEnabled: enabled, entries: blocklistEntries, updatedAt: updatedAt, sortOrder: sortOrder)
    }

    // MARK: - File format

    private struct File: Decodable {
        struct Company: Decodable { var name: String; var trackers: [Entry] }
        struct Entry: Decodable {
            var name: String; var category: TrackerCategory; var domains: [String]?; var offListDomains: [String]?; var needed: Bool?
        }
        var version: Int
        var companies: [Company]
    }
}
