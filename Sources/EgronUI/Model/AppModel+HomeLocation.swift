import Foundation
import EgronCore

extension HomeLocationSource {
    public var title: String {
        switch self {
        case .region: String(localized: "Country from Region")
        case .locationServices: String(localized: "Location Services")
        case .pinned: String(localized: "Pinned on the Map")
        }
    }
}

extension AppModel {
    /// The region's country name, the fallback for every source.
    public var regionHomeLocationName: String? { regionHomeLocation?.localizedCountry }

    /// Works out where "You" is from the chosen source, falling back to the region while it has no position.
    func refreshHomeLocation() {
        let resolved = HomeLocation.resolve(source: settings.homeLocationSource, region: regionHomeLocation,
                                            pinned: settings.pinnedHomeLocation, fix: homeLocationFix)
        if resolved != homeLocation { homeLocation = resolved }
    }

    /// Starts or stops Location Services to match the chosen source. Location Services runs only while it is the
    /// chosen source, even when macOS already allows Egron Location access for Wi-Fi names.
    func syncHomeLocator() {
        defer { refreshHomeLocation() }
        guard settings.homeLocationSource == .locationServices, started, watchesNetwork else {
            homeLocator = nil
            homeLocationFix = nil
            homeLocationState = nil
            return
        }
        if homeLocator == nil {
            homeLocator = HomeLocator(
                onFix: { [weak self] point in
                    guard let self, self.homeLocator != nil else { return }
                    self.homeLocationFix = point
                    self.refreshHomeLocation()
                },
                onState: { [weak self] state in
                    guard let self, self.homeLocator != nil else { return }
                    self.homeLocationState = state
                    // With access turned off the map goes back to the region, as Settings then says.
                    if state == .denied, self.homeLocationFix != nil {
                        self.homeLocationFix = nil
                        self.refreshHomeLocation()
                    }
                })
        }
        homeLocator?.refresh()
    }

    /// Puts "You" at a spot on the map and switches to the pinned source. Points off the map are ignored.
    public func pinHomeLocation(latitude: Double, longitude: Double) {
        let point = GeoPoint(longitude: longitude, latitude: latitude)
        guard HomeLocation.isValid(point) else { return }
        updateSettings {
            $0.pinnedHomeLocation = point
            $0.homeLocationSource = .pinned
        }
    }

    /// Forgets the pinned spot and goes back to the region.
    public func removePinnedHomeLocation() {
        updateSettings {
            $0.pinnedHomeLocation = nil
            if $0.homeLocationSource == .pinned { $0.homeLocationSource = .region }
        }
    }

    public func setHomeLocationSource(_ source: HomeLocationSource) {
        updateSettings { $0.homeLocationSource = source }
    }

    /// Asks Location Services again, after the user turned access on in System Settings, say.
    public func refreshLocationServicesFix() { homeLocator?.refresh() }
}
