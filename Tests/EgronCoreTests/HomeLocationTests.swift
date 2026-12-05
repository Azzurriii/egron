import Foundation
import Testing
@testable import EgronCore

struct HomeLocationTests {
    static let region = GeoLocation(country: "United States", countryCode: "US", latitude: 39.5, longitude: -98.4)
    static let jacksonville = GeoPoint(longitude: -81.66, latitude: 30.33)

    @Test func regionIgnoresPinAndFix() {
        let home = HomeLocation.resolve(source: .region, region: Self.region, pinned: Self.jacksonville, fix: Self.jacksonville)
        #expect(home == Self.region)
    }

    @Test func pinnedUsesThePin() throws {
        let home = try #require(HomeLocation.resolve(source: .pinned, region: Self.region, pinned: Self.jacksonville, fix: nil))
        #expect(home.latitude == 30.33 && home.longitude == -81.66 && home.hasCoordinates)
        // A pin near a border may lie in another country, so none is claimed.
        #expect(home.countryCode.isEmpty)
    }

    @Test func locationServicesUsesTheFix() throws {
        let home = try #require(HomeLocation.resolve(source: .locationServices, region: Self.region, pinned: nil, fix: Self.jacksonville))
        #expect(home.latitude == 30.33 && home.longitude == -81.66)
    }

    @Test func missingOrInvalidPositionsFallBackToTheRegion() {
        #expect(HomeLocation.resolve(source: .pinned, region: Self.region, pinned: nil, fix: nil) == Self.region)
        #expect(HomeLocation.resolve(source: .locationServices, region: Self.region, pinned: Self.jacksonville, fix: nil) == Self.region)
        let offMap = GeoPoint(longitude: 200, latitude: 10)
        #expect(HomeLocation.resolve(source: .pinned, region: Self.region, pinned: offMap, fix: nil) == Self.region)
        #expect(HomeLocation.resolve(source: .pinned, region: nil, pinned: GeoPoint(longitude: 0, latitude: 0), fix: nil) == nil)
    }

    @Test func fixesAreRoundedToAboutAKilometre() {
        let p = HomeLocation.coarse(latitude: 30.332184, longitude: -81.655651)
        #expect(p.latitude == 30.33 && p.longitude == -81.66)
    }

    @Test func settingsKeepTheChoiceAndOlderSettingsDefaultToRegion() throws {
        var s = AppSettings()
        s.homeLocationSource = .pinned
        s.pinnedHomeLocation = Self.jacksonville
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        #expect(decoded.homeLocationSource == .pinned && decoded.pinnedHomeLocation == Self.jacksonville)

        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"showAlerts":false}"#.utf8))
        #expect(old.homeLocationSource == .region && old.pinnedHomeLocation == nil)
        let future = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"homeLocationSource":"satellite"}"#.utf8))
        #expect(future.homeLocationSource == .region)
    }
}
