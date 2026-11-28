import AppKit
import EgronCore
import EgronUI

/// Builds the app's object graph.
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
        // Read-only observation stands in until the filter extension is installed and approved.
        let backend = FailoverBackend(primary: NetworkExtensionBackend(), fallback: observer)
        let model = AppModel.live(backend: backend, evaluator: CachedRuleEvaluator(), geoIP: geo, alertQueue: queue)
        queue.onOverflow = { [weak model] alert in model?.alertQueueOverflowed(alert) }
        if LicenseEdition.isOfficialBuild() {
            model.enableLicensing(service: PolarLicenseService(), vault: KeychainLicenseVault())
        }
        model.worldMap = worldMap
        if let geo {
            let month = geo.buildDate.formatted(.dateTime.month(.wide).year())
            model.geoDatabaseDescription = "\(geo.databaseType), \(month)"
        }
        // "You" on the map is the system region's country; nothing is looked up online.
        if let region = Locale.current.region?.identifier, let country = worldMap.country(code: region) {
            model.setHomeLocation(GeoLocation(country: country.name, countryCode: country.code,
                                              latitude: country.labelPoint.latitude, longitude: country.labelPoint.longitude))
        }
        model.onSettingsChanged = { settings in
            Task { await observer.setReverseDNS(settings.resolveHostNames) }
        }
        removeUntilQuitRulesWhenAppsQuit(model: model)
        return Parts(model: model, observer: observer)
    }

    /// The filter extension cannot see apps quit, so the app removes their "Until Quit" rules itself.
    private static func removeUntilQuitRulesWhenAppsQuit(model: AppModel) {
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak model] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let ids = [app.bundleIdentifier, app.executableURL?.path].compactMap { $0 }
            MainActor.assumeIsolated {
                for id in ids { model?.appDidQuit(appID: id) }
            }
        }
    }

    // MARK: - Resources

    /// The app bundle's resources, then, for `swift run`, the nearest `Resources` folder above the executable.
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
            // Xcode copies resources flat; the source tree keeps sub-folders.
            let dirs = [root.appendingPathComponent(folder, isDirectory: true), root]
            let items = dirs.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            return items.filter { $0.pathExtension.lowercased() == ext }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
    }

    /// Installs the bundled Public Suffix List used for "any server in" rules and domain grouping.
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

    /// Prefers a database in `~/Library/Application Support/Egron/GeoIP` over the bundled one, and city level
    /// over country level.
    private static func loadGeoIP(worldMap: WorldMap) -> MMDBGeoIP? {
        let userDir = Store.defaultURL().deletingLastPathComponent()
        let candidates = files(in: "GeoIP", withExtension: "mmdb", roots: [userDir]) + files(in: "GeoIP", withExtension: "mmdb", roots: resourceRoots)
        let loaded = candidates.compactMap { try? MMDBGeoIP(databaseURL: $0, worldMap: worldMap) }
        return loaded.first(where: \.isCityLevel) ?? loaded.first
    }
}
