import Foundation
import EgronCore
import EgronUI

/// Builds the real object graph: offline map, GeoIP database, rule evaluator, alert queue and traffic backend.
@MainActor
enum Composition {
    struct Parts {
        var model: AppModel
        var observer: SystemObserverBackend
    }

    static func make() -> Parts {
        installPublicSuffixList()
        let worldMap = loadWorldMap()
        let geo = loadGeoIP(worldMap: worldMap)
        let observer = SystemObserverBackend()
        let queue = AlertQueue()
        // The filter extension when it is installed and approved; read-only observation until then.
        let backend = FailoverBackend(primary: NetworkExtensionBackend(), fallback: observer)
        let model = AppModel.live(backend: backend, evaluator: CachedRuleEvaluator(), geoIP: geo, alertQueue: queue)
        // A full alert queue cannot ask about more connections: the model denies the held one, once, and says so.
        queue.onOverflow = { [weak model] alert in model?.alertQueueOverflowed(alert) }
        // Official releases sell Egron Pro; a copy built from source and signed by anyone else has everything unlocked.
        if LicenseEdition.isOfficialBuild() {
            model.enableLicensing(service: PolarLicenseService(), vault: KeychainLicenseVault())
        }
        model.worldMap = worldMap
        if let geo {
            let month = geo.buildDate.formatted(.dateTime.month(.wide).year())
            model.geoDatabaseDescription = "\(geo.databaseType), \(month)"
        }
        // "You" on the map: the label point of the system region's country. Nothing is looked up online.
        if let region = Locale.current.region?.identifier, let country = worldMap.country(code: region) {
            model.setHomeLocation(GeoLocation(country: country.name, countryCode: country.code,
                                              latitude: country.labelPoint.latitude, longitude: country.labelPoint.longitude))
        }
        model.onSettingsChanged = { settings in
            Task { await observer.setReverseDNS(settings.resolveHostNames) }
        }
        return Parts(model: model, observer: observer)
    }

    // MARK: Resources

    /// Folders searched for bundled data: the app bundle's Resources, then (for `swift run`) a `Resources` folder
    /// found by walking up from the executable.
    private static var resourceRoots: [URL] {
        var roots: [URL] = []
        if let url = Bundle.main.resourceURL { roots.append(url) }
        var dir = Bundle.main.bundleURL
        for _ in 0..<6 {
            dir.deleteLastPathComponent()
            let candidate = dir.appendingPathComponent("Resources", isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("Map").path) { roots.append(candidate) }
        }
        return roots
    }

    private static func files(in folder: String, withExtension ext: String, roots: [URL]) -> [URL] {
        roots.flatMap { root -> [URL] in
            // Xcode copies resources flat into Resources; the bundle script keeps the sub-folders.
            let dirs = [root.appendingPathComponent(folder, isDirectory: true), root]
            let items = dirs.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            return items.filter { $0.pathExtension.lowercased() == ext }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
    }

    /// "Any server in ..." rules and domain grouping use the bundled Public Suffix List (publicsuffix.org). It is
    /// read from disk only; nothing is downloaded.
    private static func installPublicSuffixList() {
        for url in files(in: "Domains", withExtension: "dat", roots: resourceRoots) {
            if let list = try? PublicSuffixList(url: url), !list.isEmpty { DomainName.install(publicSuffixList: list); return }
        }
    }

    private static func loadWorldMap() -> WorldMap {
        for url in files(in: "Map", withExtension: "geojson", roots: resourceRoots) {
            if let map = try? WorldMap(url: url), !map.isEmpty { return map }
        }
        return .empty
    }

    /// A database the user placed in `~/Library/Application Support/Egron/GeoIP` wins over the bundled one, and a
    /// city-level database wins over a country-level one.
    private static func loadGeoIP(worldMap: WorldMap) -> MMDBGeoIP? {
        let userDir = Store.defaultURL().deletingLastPathComponent()
        let candidates = files(in: "GeoIP", withExtension: "mmdb", roots: [userDir]) + files(in: "GeoIP", withExtension: "mmdb", roots: resourceRoots)
        let loaded = candidates.compactMap { try? MMDBGeoIP(databaseURL: $0, worldMap: worldMap) }
        return loaded.first(where: \.isCityLevel) ?? loaded.first
    }
}
