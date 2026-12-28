import Foundation
import CoreGraphics
import Testing
import EgronCore
@testable import EgronUI

/// Projection, viewport, hit-testing and aggregation behind the Map screen, using the real Natural Earth file.
@MainActor
@Suite("Map") struct MapGeometryTests {
    static let worldMap: WorldMap = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return (try? WorldMap(url: root.appendingPathComponent("Resources/Map/ne_110m_admin_0_countries.geojson"))) ?? .empty
    }()
    static let geometry = MapGeometry(worldMap)
    static let size = CGSize(width: 720, height: 284)   // exactly 2 points per base unit at zoom 1

    @Test func projectionCornersAndRoundTrip() throws {
        #expect(MapProjection.project(latitude: 84, longitude: -180) == CGPoint(x: 0, y: 0))
        #expect(MapProjection.project(latitude: -58, longitude: 180) == CGPoint(x: 360, y: 142))
        let p = try #require(MapProjection.project(latitude: 39, longitude: -98))
        let g = MapProjection.unproject(p)
        #expect(abs(g.latitude - 39) < 1e-9 && abs(g.longitude + 98) < 1e-9)
    }

    @Test func invalidCoordinatesNeverProject() {
        #expect(MapProjection.project(latitude: .nan, longitude: 10) == nil)
        #expect(MapProjection.project(latitude: 10, longitude: .infinity) == nil)
        #expect(MapProjection.project(latitude: 120, longitude: 0) == nil)
    }

    @Test func fitScaleAndTransformAgree() {
        let vp = MapViewport()
        #expect(MapViewport.fitScale(in: Self.size) == 2)
        let t = vp.transform(in: Self.size)
        let p = CGPoint(x: 100, y: 40)
        #expect(p.applying(t) == vp.toScreen(p, in: Self.size))
        #expect(vp.toBase(vp.toScreen(p, in: Self.size), in: Self.size).distance(to: p) < 1e-9)
    }

    @Test func zoomKeepsAnchorFixedAndClamps() {
        let anchor = CGPoint(x: 500, y: 120)
        let before = MapViewport().toBase(anchor, in: Self.size)
        let zoomed = MapViewport().zoomed(by: 4, about: anchor, in: Self.size)
        #expect(zoomed.zoom == 4)
        #expect(zoomed.toBase(anchor, in: Self.size).distance(to: before) < 1e-6)
        #expect(MapViewport().zoomed(by: 1000, about: anchor, in: Self.size).zoom == MapViewport.maxZoom)
        #expect(MapViewport().zoomed(by: 0.001, about: anchor, in: Self.size).zoom == MapViewport.minZoom)
    }

    @Test func panNeverLeavesTheMap() {
        let size = Self.size
        var vp = MapViewport().zoomed(by: 4, about: CGPoint(x: 360, y: 142), in: size)
        vp = vp.panned(by: CGSize(width: 100_000, height: 100_000), in: size)
        let topLeft = vp.toScreen(.zero, in: size)
        #expect(topLeft.x <= 1e-6 && topLeft.y <= 1e-6)
        vp = vp.panned(by: CGSize(width: -100_000, height: -100_000), in: size)
        let bottomRight = vp.toScreen(CGPoint(x: 360, y: 142), in: size)
        #expect(bottomRight.x >= size.width - 1e-6 && bottomRight.y >= size.height - 1e-6)
        // At zoom 1 the world is centred and cannot move.
        #expect(MapViewport().panned(by: CGSize(width: 50, height: 50), in: size) == MapViewport())
    }

    @Test func revealRecentresOnlyWhenOutsideTheView() throws {
        let size = Self.size
        let zoomed = MapViewport().zoomed(by: 6, about: CGPoint(x: 100, y: 100), in: size)
        let inside = zoomed.toBase(CGPoint(x: size.width / 2, y: size.height / 2), in: size)
        #expect(zoomed.revealing(inside, in: size) == zoomed)
        let far = try #require(MapProjection.project(latitude: -33, longitude: 151))
        let moved = zoomed.revealing(far, in: size)
        #expect(CGRect(origin: .zero, size: size).contains(moved.toScreen(far, in: size)))
    }

    // MARK: - Geometry and hit-testing (real outlines)

    @Test func worldMapProjectsAndFindsCountries() throws {
        try #require(!Self.worldMap.isEmpty)
        #expect(Self.geometry.countries.count > 150)
        func code(lat: Double, lon: Double) -> String? {
            MapProjection.project(latitude: lat, longitude: lon).flatMap(Self.geometry.countryCode(at:))
        }
        #expect(code(lat: 39, lon: -98) == "US")
        #expect(code(lat: 51, lon: 10) == "DE")
        #expect(code(lat: -25, lon: 133) == "AU")
        #expect(code(lat: 0, lon: -30) == nil)
        #expect(code(lat: -29.6, lon: 28.2) == "LS")         // enclave wins over South Africa
        #expect(code(lat: -30.5, lon: 24) == "ZA")
    }

    @Test func hitTestingPrefersPinsThenCountries() throws {
        let size = Self.size
        let vp = MapViewport()
        let berlin = try #require(MapProjection.project(latitude: 51, longitude: 10))
        let pin = MapPinMark(id: "DE/", countryCode: "DE", base: berlin, connections: 10, isDenied: false)
        let screen = vp.toScreen(berlin, in: size)
        #expect(MapHitTesting.hit(at: screen, in: size, viewport: vp, pins: [pin], geometry: Self.geometry, maximumConnections: 10) == .pin(id: "DE/", countryCode: "DE"))
        let zoomed = vp.zoomed(by: 20, about: screen, in: size)
        let nearby = zoomed.toScreen(CGPoint(x: berlin.x + 0.6, y: berlin.y), in: size)
        #expect(MapHitTesting.hit(at: nearby, in: size, viewport: zoomed, pins: [pin], geometry: Self.geometry, maximumConnections: 10) == .country(code: "DE"))
        let sea = try #require(MapProjection.project(latitude: 0, longitude: -30))
        #expect(MapHitTesting.hit(at: vp.toScreen(sea, in: size), in: size, viewport: vp, pins: [pin], geometry: Self.geometry, maximumConnections: 10) == nil)
    }

    @Test func pinSizingAndLabels() {
        #expect(MapPinMark.diameter(connections: 100, maximum: 100) == 42)
        #expect(MapPinMark.diameter(connections: 1, maximum: 10_000) == 12 + (0.01 * 30).rounded())
        #expect(MapPinMark.label(for: 431) == "431")
        #expect(MapPinMark.label(for: 1_840) == "1.8k")
    }

    @Test func flagsOnlyForTwoLetterCodes() {
        #expect(CountryFlagLibrary.key(for: "US") == "us")
        #expect(CountryFlagLibrary.key(for: "de") == "de")
        #expect(CountryFlagLibrary.key(for: "LAN") == nil)
        #expect(CountryFlagLibrary.key(for: "U1") == nil)
        #expect(CountryFlagLibrary.key(for: "") == nil)
    }

    @MainActor @Test func bundledFlagsLoad() throws {
        let url = try #require(Self.bundledFlags())
        let flags = CountryFlagLibrary(url: url)
        let us = try #require(flags.image(for: "US"))
        #expect(us.representations.first?.pixelsWide == 120 && us.representations.first?.pixelsHigh == 90)
        #expect(flags.image(for: "vn") != nil)
        #expect(flags.flag(for: "vn")?.isRectangular == true)
        #expect(flags.flag(for: "np")?.isRectangular == false)
        #expect(flags.image(for: "??") == nil)
        #expect(CountryFlagLibrary.empty.image(for: "US") == nil)
    }

    /// `Resources/Flags/flags.json` in the source tree above this file.
    static func bundledFlags() -> URL? {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<4 {
            dir.deleteLastPathComponent()
            let url = dir.appendingPathComponent("Resources/Flags/flags.json")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    static let app = AppIdentity(name: "Chat", bundleID: "com.example.chat", path: "/Applications/Chat.app/Contents/MacOS/Chat", signing: .apple)
    static let other = AppIdentity(name: "Browser", bundleID: "com.example.browser", path: "/Applications/Browser.app/Contents/MacOS/Browser", signing: .apple)

    static func flow(_ app: AppIdentity, host: String, geo: GeoLocation?, deny: Bool = false, count: Int = 1, bytes: UInt64 = 0) -> Connection {
        let ep = Endpoint(host: host, ip: "203.0.113.1", port: 443, transport: .tcp, geo: geo)
        let verdict = Verdict(action: deny ? .deny : .allow, source: .modeDefault(.alert), reason: "test")
        return Connection(app: app, endpoint: ep, bytesSent: bytes, bytesReceived: 0, connectionCount: count, verdict: verdict)
    }

    static let ashburn = GeoLocation(city: "Ashburn", country: "United States", countryCode: "US", latitude: 39, longitude: -77.5)
    static let seattle = GeoLocation(city: "Seattle", country: "United States", countryCode: "US", latitude: 47.6, longitude: -122.3)
    static let germany = GeoLocation(country: "Germany", countryCode: "DE", latitude: 51, longitude: 10)

    @Test func aggregateSplitsByVerdictAndSkipsLocal() throws {
        let flows = [
            Self.flow(Self.app, host: "a.example", geo: Self.ashburn, count: 5, bytes: 100),
            Self.flow(Self.app, host: "b.example", geo: Self.seattle, deny: true, count: 2, bytes: 10),
            Self.flow(Self.other, host: "c.example", geo: Self.germany, count: 3, bytes: 7),
            Self.flow(Self.other, host: "lan.example", geo: .local),
            Self.flow(Self.other, host: "nowhere.example", geo: nil),
        ]
        let all = MapAggregate.make(from: flows)
        #expect(all.countries.map(\.countryCode) == ["US", "DE"])
        #expect(all.stat(for: "US")?.connections == 7 && all.stat(for: "US")?.denied == 2 && all.stat(for: "US")?.bytes == 110)
        #expect(all.pins.count == 3)
        #expect(all.pins.first { $0.city == "Seattle" }?.allDenied == true)

        let denied = MapAggregate.make(from: flows, show: .denied)
        #expect(denied.countries.map(\.countryCode) == ["US"])
        #expect(denied.stat(for: "US")?.connections == 2 && denied.stat(for: "US")?.bytes == 10)

        let allowed = MapAggregate.make(from: flows, show: .allowed)
        #expect(allowed.stat(for: "US")?.connections == 5 && allowed.stat(for: "US")?.denied == 0)

        let oneApp = MapAggregate.make(from: flows, appID: Self.other.id)
        #expect(oneApp.countries.map(\.countryCode) == ["DE"])
    }

    @Test func countryLevelAndInvalidPins() {
        let nan = GeoLocation(country: "Singapore", countryCode: "SG", latitude: .nan, longitude: .nan)
        let flows = [Self.flow(Self.app, host: "a.example", geo: Self.germany), Self.flow(Self.app, host: "b.example", geo: nan)]
        let agg = MapAggregate.make(from: flows)
        #expect(agg.isCountryLevel)
        #expect(agg.countries.count == 2)          // Singapore stays selectable in the list
        #expect(agg.marks().map(\.countryCode) == ["DE"])   // but gets no pin
        #expect(!MapAggregate.make(from: [Self.flow(Self.app, host: "a", geo: Self.ashburn)]).isCountryLevel)
    }

    @Test func allMatchesTheModelQueries() {
        let m = AppModel.preview
        for f in [Self.flow(Self.app, host: "a.example", geo: Self.ashburn, count: 3, bytes: 5),
                  Self.flow(Self.other, host: "b.example", geo: Self.germany, deny: true, count: 2, bytes: 9)] {
            m.handle(.opened(f))
        }
        m.refreshConnections()
        let agg = MapAggregate.make(from: m.connectionsInRange(.h24))
        #expect(agg.countries == m.countryStats())
        #expect(agg.pins == m.mapPins())
    }

    // MARK: - Cities

    static let springfieldIL = GeoLocation(city: "Springfield", country: "United States", countryCode: "US", latitude: 39.8, longitude: -89.6, region: "Illinois")
    static let springfieldMA = GeoLocation(city: "Springfield", country: "United States", countryCode: "US", latitude: 42.1, longitude: -72.6, region: "Massachusetts")
    static let paris = GeoLocation(city: "Paris", country: "France", countryCode: "FR", latitude: 48.86, longitude: 2.35, region: "Île-de-France")
    static let lyon = GeoLocation(city: "Lyon", country: "France", countryCode: "FR", latitude: 45.76, longitude: 4.84, region: "Auvergne-Rhône-Alpes")

    @Test func sameNamedCitiesInDifferentRegionsStayApart() {
        let flows = [Self.flow(Self.app, host: "a.example", geo: Self.springfieldIL, count: 2),
                     Self.flow(Self.other, host: "b.example", geo: Self.springfieldMA, count: 1),
                     Self.flow(Self.other, host: "c.example", geo: Self.springfieldMA, count: 4)]
        let agg = MapAggregate.make(from: flows)
        #expect(agg.pins.count == 2)
        #expect(agg.pins.map(\.placeName) == ["Springfield, Massachusetts", "Springfield, Illinois"])
        #expect(agg.pinApps[Self.springfieldMA.id] == 1 && agg.countryApps["US"] == 2)
        #expect(agg.cities(in: "US").count == 2 && agg.cities(in: "FR").isEmpty)
    }

    @Test func selectionNarrowsToACity() {
        let inParis = Self.flow(Self.app, host: "a.example", geo: Self.paris)
        let inLyon = Self.flow(Self.app, host: "b.example", geo: Self.lyon)
        let inBerlin = Self.flow(Self.app, host: "c.example", geo: Self.germany)
        let country = MapSelection(countryCode: "FR")
        #expect(country.includes(inParis) && country.includes(inLyon) && !country.includes(inBerlin))
        let city = MapSelection(countryCode: "FR", cityID: Self.paris.id)
        #expect(city.includes(inParis) && !city.includes(inLyon))
        #expect(!MapSelection().includes(inParis))
    }

    @Test func modelClearsTheCityWhenTheCountryChanges() {
        let m = AppModel.preview
        m.selectedCountryCode = "FR"
        m.selectedCityID = Self.paris.id
        m.selectedCountryCode = "FR"
        #expect(m.selectedCityID == Self.paris.id)
        m.selectedCountryCode = "DE"
        #expect(m.selectedCityID == nil)
    }

    static func mark(_ id: String, _ code: String, lat: Double, lon: Double, connections: Int, denied: Int = 0) -> MapPinMark {
        MapPinMark(id: id, countryCode: code, base: MapProjection.project(latitude: lat, longitude: lon)!, connections: connections,
                   isDenied: denied >= connections, denied: denied, name: id)
    }

    @Test func nearbyPlacesGroupAtLowZoomAndSplitWhenZoomedIn() {
        let marks = [Self.mark("Paris", "FR", lat: 48.86, lon: 2.35, connections: 10),
                     Self.mark("Brussels", "BE", lat: 50.85, lon: 4.35, connections: 4, denied: 4),
                     Self.mark("Tokyo", "JP", lat: 35.68, lon: 139.69, connections: 6)]
        let world = MapClustering.cluster(marks, scale: 2)
        #expect(world.count == 2)
        let europe = world[0]
        #expect(europe.isGroup && europe.id == "group:Paris" && europe.connections == 14 && europe.denied == 4)
        #expect(europe.leader.id == "Paris" && europe.countryCodes == ["FR", "BE"] && !europe.isDenied)
        #expect(world[1].id == "Tokyo" && !world[1].isGroup)

        let zoomed = MapClustering.cluster(marks, scale: 40)
        #expect(zoomed.count == 3 && zoomed.allSatisfy { !$0.isGroup })
        #expect(zoomed.first { $0.id == "Brussels" }?.isDenied == true)
        // Same input, same zoom, same answer, whatever order the marks come in.
        #expect(MapClustering.cluster(marks.reversed(), scale: 2) == world)
    }

    @Test func citiesAFewKilometresApartSplitAtFullZoom() {
        // Hong Kong districts, 7 to 10 km apart.
        let marks = [Self.mark("Kowloon", "HK", lat: 22.3193, lon: 114.169, connections: 40),
                     Self.mark("Chai Wan", "HK", lat: 22.2678, lon: 114.236, connections: 5),
                     Self.mark("Tseung Kwan O", "HK", lat: 22.3119, lon: 114.257, connections: 2)]
        let size = CGSize(width: 900, height: 500)
        #expect(MapClustering.cluster(marks, scale: MapViewport().scale(in: size)).count == 1)
        let deepest = MapViewport().zoomed(by: .infinity, about: .zero, in: size)
        #expect(MapClustering.cluster(marks, scale: deepest.scale(in: size)).count == 3)
    }

    @Test func clusterHitTestingUsesTheGroupMarker() throws {
        let marks = [Self.mark("Paris", "FR", lat: 48.86, lon: 2.35, connections: 10),
                     Self.mark("Brussels", "BE", lat: 50.85, lon: 4.35, connections: 4)]
        let vp = MapViewport()
        let clusters = MapClustering.cluster(marks, scale: vp.scale(in: Self.size))
        try #require(clusters.count == 1)
        let at = vp.toScreen(clusters[0].base, in: Self.size)
        #expect(MapHitTesting.hit(at: at, in: Self.size, viewport: vp, clusters: clusters, geometry: Self.geometry,
                                  maximumConnections: 14) == .pin(id: "group:Paris", countryCode: "FR"))
    }

    @Test func fittingShowsEveryPlace() throws {
        let a = try #require(MapProjection.project(latitude: 48.86, longitude: 2.35))
        let b = try #require(MapProjection.project(latitude: 35.68, longitude: 139.69))
        let rect = CGRect(origin: a, size: .zero).union(CGRect(origin: b, size: .zero))
        let size = CGSize(width: 900, height: 500)
        let vp = MapViewport.fitting(rect, in: size)
        let inside = CGRect(origin: .zero, size: size).insetBy(dx: 47, dy: 47)
        #expect(inside.contains(vp.toScreen(a, in: size)) && inside.contains(vp.toScreen(b, in: size)))
        #expect(vp.zoom > 1)
        // One place zooms in, but not all the way.
        let single = MapViewport.fitting(CGRect(origin: a, size: .zero), in: size)
        #expect(single.zoom == 12)
        #expect(MapViewport.fitting(.null, in: size) == MapViewport())
    }

    @Test func groupLocationNamesTheSharedCity() {
        let two = [Self.flow(Self.app, host: "a", geo: Self.paris), Self.flow(Self.other, host: "b", geo: Self.paris)]
        #expect(GroupLocation.text(for: two, groupedByCountry: false) == "Paris, FR")
        let france = [Self.flow(Self.app, host: "a", geo: Self.paris), Self.flow(Self.app, host: "b", geo: Self.lyon)]
        #expect(GroupLocation.text(for: france, groupedByCountry: false) == "France")
        #expect(GroupLocation.text(for: france, groupedByCountry: true) == "2 servers, 2 cities")
        let mixed = france + [Self.flow(Self.app, host: "c", geo: Self.germany)]
        #expect(GroupLocation.text(for: mixed, groupedByCountry: false) == "2 countries")
        #expect(GroupLocation.text(for: [Self.flow(Self.app, host: "d", geo: nil)], groupedByCountry: false) == "Unknown")
        #expect(Self.springfieldIL.localizedPlaceName == "Springfield, Illinois, United States")
    }

    @Test func newDatabaseMovesHistoryToCities() {
        let m = AppModel.preview
        let saved = Self.flow(Self.app, host: "a.example", geo: Self.germany)
        m.handle(.opened(saved))
        m.refreshConnections()
        let id = m.connections[0].id
        let berlin = GeoLocation(city: "Berlin", country: "Germany", countryCode: "DE", latitude: 52.52, longitude: 13.4, region: "Land Berlin")
        m.applyLocations([id: (berlin, nil), "gone": (berlin, nil)])
        #expect(m.connections[0].endpoint.geo == berlin)
        #expect(MapAggregate.make(from: m.connections).pins.map(\.city) == ["Berlin"])
    }
}

private extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
}
