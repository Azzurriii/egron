import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor
struct HomeLocationModelTests {
    static let region = GeoLocation(country: "United States", countryCode: "US", latitude: 39.5, longitude: -98.4)

    @Test func pinningMovesYouAndRemovingThePinGoesBackToTheRegion() {
        let m = AppModel.preview
        m.setRegionHomeLocation(Self.region)
        #expect(m.homeLocation == Self.region)

        m.pinHomeLocation(latitude: 30.33, longitude: -81.66)
        #expect(m.settings.homeLocationSource == .pinned)
        #expect(m.homeLocation?.latitude == 30.33 && m.homeLocation?.longitude == -81.66)

        // Choosing another source keeps the pin, so choosing Pinned again brings it back.
        m.setHomeLocationSource(.region)
        #expect(m.homeLocation == Self.region)
        m.setHomeLocationSource(.pinned)
        #expect(m.homeLocation?.latitude == 30.33)

        m.removePinnedHomeLocation()
        #expect(m.settings.homeLocationSource == .region && m.settings.pinnedHomeLocation == nil && m.homeLocation == Self.region)
    }

    @Test func switchingFromAPinToLocationServicesDropsThePinFromTheMap() async {
        let m = AppModel(store: try! Store(location: .memory))
        m.watchesNetwork = false; m.loginItem = NoLoginItem()
        m.setRegionHomeLocation(Self.region)
        await m.start()
        m.pinHomeLocation(latitude: 30.33, longitude: -81.66)
        m.setHomeLocationSource(.locationServices)
        #expect(m.homeLocation == Self.region)
        await m.stop()
    }

    @Test func pointsOffTheMapAreIgnored() {
        let m = AppModel.preview
        m.setRegionHomeLocation(Self.region)
        m.pinHomeLocation(latitude: 95, longitude: 10)
        #expect(m.settings.homeLocationSource == .region && m.settings.pinnedHomeLocation == nil)
    }

    @Test func locationServicesShowsTheRegionUntilAPositionArrives() async {
        let m = AppModel(store: try! Store(location: .memory))
        m.watchesNetwork = false; m.loginItem = NoLoginItem()
        m.setRegionHomeLocation(Self.region)
        await m.start()
        m.setHomeLocationSource(.locationServices)
        // With network watching off (as in tests) Location Services never starts.
        #expect(m.homeLocator == nil && m.homeLocationState == nil && m.homeLocation == Self.region)
        await m.stop()
    }

    @Test func thePinSurvivesARelaunch() async throws {
        let store = try Store(location: .memory)
        let m = AppModel(store: store)
        m.watchesNetwork = false; m.loginItem = NoLoginItem()
        await m.start()
        m.pinHomeLocation(latitude: 21.03, longitude: 105.85)
        await m.flushPersistence()
        await m.stop()

        let again = AppModel(store: store)
        again.watchesNetwork = false; again.loginItem = NoLoginItem()
        again.setRegionHomeLocation(Self.region)
        await again.start()
        #expect(again.homeLocation?.latitude == 21.03 && again.homeLocation?.longitude == 105.85)
        await again.stop()
    }
}
