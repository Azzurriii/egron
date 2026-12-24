import Foundation

/// The GeoIP and network (ASN) databases in use, swappable while the app runs. Databases in the user folder
/// (`~/Library/Application Support/Egron/GeoIP`) are preferred over bundled ones, city level over country level,
/// and among city databases the newest build wins. Of the network databases, bundled or not, the newest wins, so an
/// app update is never held back by an older download.
public final class GeoIPLibrary: GeoIPResolving, @unchecked Sendable {
    public struct Info: Sendable, Equatable {
        public var databaseType: String
        public var buildDate: Date
        public var isCityLevel: Bool
        public var url: URL
        /// The file Egron downloaded itself (DB-IP City Lite), which it may update or remove.
        public var isDownloaded: Bool
    }

    public let userFolder: URL
    private let bundledFiles: [URL]
    private let worldMap: WorldMap
    private let lock = NSLock()
    private var current: (geo: MMDBGeoIP, info: Info)?
    private var networks: MMDBReader?

    public init(userFolder: URL, bundledFiles: [URL], worldMap: WorldMap) {
        self.userFolder = userFolder
        self.bundledFiles = bundledFiles
        self.worldMap = worldMap
        reload()
    }

    public var info: Info? { lock.withLock { current?.info } }

    /// When the network database in use was built; `nil` when none could be loaded.
    public var networkBuildDate: Date? { lock.withLock { networks?.metadata.buildEpoch } }

    public var downloadedFileURL: URL { userFolder.appendingPathComponent(DBIPDatabase.city.fileName) }

    public func lookup(ip: String) -> GeoLocation? {
        let geo = lock.withLock { current?.geo }
        return geo?.lookup(ip: ip)
    }

    public func network(ip: String) -> AutonomousSystem? {
        guard let reader = lock.withLock({ networks }), let address = IPAddress(ip), !MMDBGeoIP.isNonRoutable(address),
              let record = reader.lookup(ip),
              case .uint(let value)? = record["autonomous_system_number"], let number = UInt32(exactly: value) else { return nil }
        return AutonomousSystem(number: number, name: record["autonomous_system_organization"]?.stringValue ?? "")
    }

    /// Re-reads the folders and switches to the best database. Returns what is now in use.
    @discardableResult
    public func reload() -> Info? {
        let userFiles = ((try? FileManager.default.contentsOfDirectory(at: userFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "mmdb" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let downloaded = downloadedFileURL.standardizedFileURL
        var loaded: [(geo: MMDBGeoIP, info: Info)] = []
        var newestNetworks: MMDBReader?
        for url in userFiles + bundledFiles {
            guard let reader = try? MMDBReader(url: url) else { continue }
            // A network database has no locations, so it must never be picked for them.
            if DBIPDatabase.asn.matches(databaseType: reader.metadata.databaseType) {
                if reader.metadata.buildEpoch > newestNetworks?.metadata.buildEpoch ?? .distantPast { newestNetworks = reader }
                continue
            }
            let geo = MMDBGeoIP(reader: reader, worldMap: worldMap)
            loaded.append((geo, Info(databaseType: geo.databaseType, buildDate: geo.buildDate, isCityLevel: geo.isCityLevel,
                                     url: url, isDownloaded: url.standardizedFileURL == downloaded)))
        }
        let best = loaded.filter(\.info.isCityLevel).max { $0.info.buildDate < $1.info.buildDate } ?? loaded.first
        lock.withLock { current = best; networks = newestNetworks }
        return best?.info
    }

    /// Deletes the downloaded city database and falls back to the next best one.
    @discardableResult
    public func removeDownloaded() throws -> Info? {
        if FileManager.default.fileExists(atPath: downloadedFileURL.path) {
            try FileManager.default.removeItem(at: downloadedFileURL)
        }
        return reload()
    }
}
