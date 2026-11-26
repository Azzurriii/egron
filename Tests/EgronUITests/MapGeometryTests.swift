import Foundation
import CoreGraphics
import Testing
import EgronCore
@testable import EgronUI

/// Projection, viewport, hit-testing and aggregation behind the Map screen. The real Natural Earth file is read
/// from the repository (test input only: the screen itself only reads `AppModel.worldMap`).
@MainActor
@Suite("Map") struct MapGeometryTests {
    static let worldMap: WorldMap = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return (try? WorldMap(url: root.appendingPathComponent("Resources/Map/ne_110m_admin_0_countries.geojson"))) ?? .empty
    }()
    static let geometry = MapGeometry(worldMap)
    static let size = CGSize(width: 720, height: 284)   // exactly 2 points per base unit at zoom 1

    // MARK: Projection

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

    // MARK: Viewport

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
        #expect(topLeft.x <= 1e-6 && topLeft.y <= 1e-6)            // map edge never passes the view edge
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

    // MARK: Geometry and hit-testing (real outlines)

    @Test func worldMapProjectsAndFindsCountries() throws {
        try #require(!Self.worldMap.isEmpty)
        #expect(Self.geometry.countries.count > 150)
        func code(lat: Double, lon: Double) -> String? {
            MapProjection.project(latitude: lat, longitude: lon).flatMap(Self.geometry.countryCode(at:))
        }
        #expect(code(lat: 39, lon: -98) == "US")
        #expect(code(lat: 51, lon: 10) == "DE")
        #expect(code(lat: -25, lon: 133) == "AU")
        #expect(code(lat: 0, lon: -30) == nil)               // mid-Atlantic
        #expect(code(lat: -29.6, lon: 28.2) == "LS")         // enclave wins over South Africa
        #expect(code(lat: -30.5, lon: 24) == "ZA")
    }

    @Test func hitTestingPrefersPinsThenCountries() throws {
        let size = Self.size
        let vp = MapViewport()
        let berlin = try #require(MapProjection.project(latitude: 51, longitude: 10))
        let pin = MapPinMark(id: "DE/", countryCode: "DE", base: berlin, connections: 10, isDenied: false)
        let screen = vp.toScreen(berlin, in: size)
        // On the pin: the pin, and it carries its country.
        #expect(MapHitTesting.hit(at: screen, in: size, viewport: vp, pins: [pin], geometry: Self.geometry, maximumConnections: 10) == .pin(id: "DE/", countryCode: "DE"))
        // Well outside the pin's radius but still inside Germany at high zoom: the country.
        let zoomed = vp.zoomed(by: 20, about: screen, in: size)
        let nearby = zoomed.toScreen(CGPoint(x: berlin.x + 0.6, y: berlin.y), in: size)
        #expect(MapHitTesting.hit(at: nearby, in: size, viewport: zoomed, pins: [pin], geometry: Self.geometry, maximumConnections: 10) == .country(code: "DE"))
        // Open sea.
        let sea = try #require(MapProjection.project(latitude: 0, longitude: -30))
        #expect(MapHitTesting.hit(at: vp.toScreen(sea, in: size), in: size, viewport: vp, pins: [pin], geometry: Self.geometry, maximumConnections: 10) == nil)
    }

    // MARK: Pins, flags

    @Test func pinSizingAndLabels() {
        #expect(MapPinMark.diameter(connections: 100, maximum: 100) == 42)
        #expect(MapPinMark.diameter(connections: 1, maximum: 10_000) == 12 + (0.01 * 30).rounded())
        #expect(MapPinMark.label(for: 431) == "431")
        #expect(MapPinMark.label(for: 1_840) == "1.8k")
    }

    @Test func flagEmojiOnlyForTwoLetterCodes() {
        #expect(CountryFlag.emoji(for: "US") == "🇺🇸")
        #expect(CountryFlag.emoji(for: "de") == "🇩🇪")
        #expect(CountryFlag.emoji(for: "LAN") == nil)
        #expect(CountryFlag.emoji(for: "U1") == nil)
        #expect(CountryFlag.emoji(for: "") == nil)
    }

    // MARK: Aggregation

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
}

private extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
}
