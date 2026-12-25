import Foundation
import Testing
@testable import EgronCore

/// Uses the bundled DB-IP country and network (ASN) databases and Natural Earth outlines. The city-level tests also need a real
/// DB-IP City Lite archive (`dbip-city-lite-YYYY-MM.mmdb.gz` from download.db-ip.com) named by the
/// `EGRON_CITY_DB_GZ` environment variable; without it they are skipped.
@Suite("GeoIP") struct GeoIPTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let countryDB = root.appendingPathComponent("Resources/GeoIP/dbip-country-lite.mmdb")
    static let networkDB = root.appendingPathComponent("Resources/GeoIP/dbip-asn-lite.mmdb")
    static let worldMap = (try? WorldMap(url: root.appendingPathComponent("Resources/Map/ne_110m_admin_0_countries.geojson"))) ?? .empty
    static let cityArchive = ProcessInfo.processInfo.environment["EGRON_CITY_DB_GZ"].map(URL.init(fileURLWithPath:))

    static func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("egron-geoip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Compresses with the system gzip, keeping the original name in the header (the FNAME field).
    static func gzip(_ file: URL, into folder: URL) throws -> URL {
        let copy = folder.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: copy)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-N", copy.path]
        try process.run()
        process.waitUntilExit()
        return copy.appendingPathExtension("gz")
    }

    // MARK: - Gunzip

    @Test func gunzipRestoresTheOriginalBytes() throws {
        let dir = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = try Self.gzip(Self.countryDB, into: dir)
        let out = dir.appendingPathComponent("out.mmdb")
        let written = try Gunzip.decompress(archive, to: out, chunkSize: 64 * 1024)
        let original = try Data(contentsOf: Self.countryDB)
        #expect(written == UInt64(original.count))
        #expect(try Data(contentsOf: out) == original)
    }

    @Test func gunzipRejectsOtherFiles() throws {
        let dir = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: Gunzip.Failure.notGzip) { try Gunzip.decompress(Self.countryDB, to: dir.appendingPathComponent("x")) }
    }

    @Test func gunzipRejectsATruncatedArchive() throws {
        let dir = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = try Self.gzip(Self.countryDB, into: dir)
        let data = try Data(contentsOf: archive)
        try data.prefix(data.count / 2).write(to: archive)
        #expect(throws: (any Error).self) { try Gunzip.decompress(archive, to: dir.appendingPathComponent("x")) }
    }

    @Test func gzipHeaderFields() throws {
        let plain: [UInt8] = [0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 3]
        #expect(try Gunzip.headerLength(Data(plain)) == 10)
        let named = [0x1F, 0x8B, 8, 0x08, 0, 0, 0, 0, 0, 3] + Array("a.mmdb".utf8) + [0]
        #expect(try Gunzip.headerLength(Data(named)) == 17)
        let extra: [UInt8] = [0x1F, 0x8B, 8, 0x04, 0, 0, 0, 0, 0, 3, 0x2C, 0x01] + Array(repeating: 0, count: 300)
        #expect(try Gunzip.headerLength(Data(extra)) == 312)
    }

    // MARK: - Releases

    @Test func releaseMonthsAreUTC() {
        // 2026-12-01 00:30 UTC is still November in New York but December for DB-IP.
        let date = Date(timeIntervalSince1970: 1_796_085_000)
        #expect(DBIPDatabase.month(of: date) == "2026-12")
        #expect(DBIPDatabase.candidateMonths(now: date) == ["2026-12", "2026-11"])
        #expect(DBIPDatabase.city.url(month: "2026-12").absoluteString == "https://download.db-ip.com/free/dbip-city-lite-2026-12.mmdb.gz")
        #expect(DBIPDatabase.asn.url(month: "2026-12").absoluteString == "https://download.db-ip.com/free/dbip-asn-lite-2026-12.mmdb.gz")
        let january = Date(timeIntervalSince1970: 1_799_000_000) // 2027-01-03
        #expect(DBIPDatabase.candidateMonths(now: january) == ["2027-01", "2026-12"])
    }

    @Test func updateIsDueOnlyInALaterMonth() {
        let build = Date(timeIntervalSince1970: 1_793_000_000) // 2026-10-26
        #expect(!DBIPDatabase.isUpdateDue(installedBuild: build, now: build.addingTimeInterval(3 * 86_400)))
        #expect(DBIPDatabase.isUpdateDue(installedBuild: build, now: build.addingTimeInterval(7 * 86_400)))
    }

    @Test func installRefusesACountryDatabase() throws {
        let dir = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = try Self.gzip(Self.countryDB, into: dir)
        let folder = dir.appendingPathComponent("GeoIP")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(throws: DBIPDatabase.Failure.wrongType("DBIP-Country-Lite", expected: .city)) { try DBIPDatabase.city.install(archive: archive, into: folder) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    // MARK: - Lookup

    @Test func countryDatabasePlacesAddressesOnTheCountryLabelPoint() throws {
        let geo = try MMDBGeoIP(databaseURL: Self.countryDB, worldMap: Self.worldMap)
        #expect(!geo.isCityLevel)
        let g = try #require(geo.lookup(ip: "1.1.1.1"))
        #expect(!g.hasCity)
        let label = try #require(Self.worldMap.country(code: g.countryCode)?.labelPoint)
        #expect(g.latitude == label.latitude && g.longitude == label.longitude)
        #expect(geo.lookup(ip: "192.168.1.4") == .local)
    }

    @Test func libraryFallsBackToTheBundledDatabase() throws {
        let dir = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = GeoIPLibrary(userFolder: dir.appendingPathComponent("GeoIP"), bundledFiles: [Self.countryDB], worldMap: Self.worldMap)
        let info = try #require(library.info)
        #expect(!info.isCityLevel && !info.isDownloaded)
        #expect(library.lookup(ip: "8.8.8.8")?.countryCode == "US")
        #expect(try library.removeDownloaded()?.url == Self.countryDB)
    }

    // MARK: - Networks

    /// Only numbers are checked: DB-IP words an organization's name differently from month to month.
    @Test func networkDatabaseNamesTheNetwork() throws {
        let library = GeoIPLibrary(userFolder: URL(fileURLWithPath: "/nonexistent"), bundledFiles: [Self.networkDB], worldMap: .empty)
        #expect(library.info == nil && library.networkBuildDate != nil)
        for (ip, number) in [("151.101.1.69", 54113), ("8.8.8.8", 15169), ("1.1.1.1", 13335), ("2606:4700:4700::1111", 13335),
                             ("::ffff:8.8.8.8", 15169)] as [(String, UInt32)] {
            let network = try #require(library.network(ip: ip), "\(ip)")
            #expect(network.number == number && !network.name.isEmpty)
            #expect(network.label == "\(network.name) (AS\(number))")
        }
        for ip in ["192.168.1.4", "127.0.0.1", "fe80::1", "", "example.com"] { #expect(library.network(ip: ip) == nil, "\(ip)") }
    }

    /// The network file sorts first by name and has no locations, wherever it is.
    @Test func networkDatabaseIsNeverUsedForLocations() throws {
        let dir = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundled = GeoIPLibrary(userFolder: dir, bundledFiles: [Self.networkDB, Self.countryDB], worldMap: Self.worldMap)
        #expect(bundled.lookup(ip: "8.8.8.8")?.countryCode == "US")
        #expect(bundled.network(ip: "8.8.8.8")?.number == 15169)

        let archive = try Self.gzip(Self.networkDB, into: dir)
        let folder = dir.appendingPathComponent("GeoIP")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(try DBIPDatabase.asn.install(archive: archive, into: folder).lastPathComponent == "dbip-asn-lite.mmdb")
        let downloaded = GeoIPLibrary(userFolder: folder, bundledFiles: [Self.countryDB], worldMap: Self.worldMap)
        #expect(downloaded.info?.url == Self.countryDB)
        #expect(downloaded.lookup(ip: "8.8.8.8")?.countryCode == "US")
        #expect(downloaded.network(ip: "8.8.8.8")?.number == 15169)
    }

    @Test func installRefusesAnotherKindOfDatabase() throws {
        let dir = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = try Self.gzip(Self.countryDB, into: dir)
        #expect(throws: DBIPDatabase.Failure.wrongType("DBIP-Country-Lite", expected: .asn)) { try DBIPDatabase.asn.install(archive: archive, into: dir) }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(DBIPDatabase.asn.fileName).path))
    }

    /// Connections saved before networks were recorded still load.
    @Test func endpointWithoutANetworkDecodes() throws {
        let saved = Data(#"{"ip":"8.8.8.8","port":443,"transport":"tcp"}"#.utf8)
        let endpoint = try JSONDecoder().decode(Endpoint.self, from: saved)
        #expect(endpoint.network == nil && endpoint.networkLabel == "Unknown")
        #expect(Endpoint(host: nil, ip: "10.0.0.1", port: 80, transport: .tcp, geo: .local).networkLabel == "Local network")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["EGRON_NETWORK_TESTS"] == "1", "Set EGRON_NETWORK_TESTS=1 to download from DB-IP"))
    func downloadsTheNewestNetworkRelease() async throws {
        let dir = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let installed = try await DBIPDatabase.asn.download(into: dir)
        #expect(DBIPDatabase.candidateMonths(now: Date()).contains(installed.month))
        let library = GeoIPLibrary(userFolder: dir, bundledFiles: [], worldMap: .empty)
        #expect(library.network(ip: "8.8.8.8")?.number == 15169)
    }

    /// Downloads the real release from download.db-ip.com (about 60 MB). Opt in with EGRON_NETWORK_TESTS=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["EGRON_NETWORK_TESTS"] == "1", "Set EGRON_NETWORK_TESTS=1 to download from DB-IP"))
    func downloadsTheNewestRelease() async throws {
        let dir = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let progress = ProgressLog()
        let installed = try await DBIPDatabase.city.download(into: dir) { progress.add($0) }
        #expect(DBIPDatabase.candidateMonths(now: Date()).contains(installed.month))
        let reader = try MMDBReader(url: installed.url)
        #expect(reader.metadata.databaseType.localizedCaseInsensitiveContains("city"))
        #expect(DBIPDatabase.candidateMonths(now: Date()).contains(DBIPDatabase.month(of: reader.metadata.buildEpoch)))
        let seen = progress.values
        #expect(!seen.isEmpty, "no progress")
        #expect(seen == seen.sorted(), "\(seen)")
        #expect(seen.count <= 101)
    }

    final class ProgressLog: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [Double] = []
        func add(_ v: Double) { lock.withLock { log.append(v) } }
        var values: [Double] { lock.withLock { log } }
    }

    @Test(.enabled(if: cityArchive != nil, "Set EGRON_CITY_DB_GZ to a DB-IP City Lite .mmdb.gz"))
    func cityDatabaseInstallsAndWinsOverTheBundledOne() throws {
        let archive = try #require(Self.cityArchive)
        let dir = try Self.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("GeoIP")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = GeoIPLibrary(userFolder: folder, bundledFiles: [Self.countryDB], worldMap: Self.worldMap)
        #expect(library.info?.isCityLevel == false)

        let installed = try DBIPDatabase.city.install(archive: archive, into: folder)
        #expect(installed.lastPathComponent == DBIPDatabase.city.fileName)
        let info = try #require(library.reload())
        #expect(info.isCityLevel && info.isDownloaded)

        let g = try #require(library.lookup(ip: "8.8.8.8"))
        #expect(g.countryCode == "US" && g.hasCity && g.region?.isEmpty == false)
        let label = try #require(Self.worldMap.country(code: "US")?.labelPoint)
        #expect(g.latitude != label.latitude || g.longitude != label.longitude)
        // Same-named cities in different regions are separate places.
        #expect(g.id == "US/\(g.region ?? "")/\(g.city)")

        // Installing again replaces the file in place.
        _ = try DBIPDatabase.city.install(archive: archive, into: folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [DBIPDatabase.city.fileName])

        #expect(try library.removeDownloaded()?.isCityLevel == false)
        #expect(library.lookup(ip: "8.8.8.8")?.hasCity == false)
    }
}
