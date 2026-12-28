import Foundation
import CoreLocation
import EgronCore

/// What Location Services can tell Egron about this Mac's position.
public enum HomeLocatorState: Sendable, Hashable {
    /// Location access was never asked for.
    case notDetermined
    /// Location access is off for Egron, or Location Services is off for the whole Mac.
    case denied
    /// Asked for a position and waiting for the answer.
    case locating
    case located
    /// Location Services could not find a position.
    case failed(String)
}

/// Reads this Mac's position for the map, only while the user chose Location Services for it. Each read is one
/// request at kilometre accuracy, made when it starts and again when the network changes; nothing runs in between,
/// and nothing is stored. Kept apart from `NetworkWatcher`, which only ever reads the Wi-Fi name.
final class HomeLocator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let onFix: @MainActor (GeoPoint) -> Void
    private let onState: @MainActor (HomeLocatorState) -> Void
    private var located = false

    /// Calls back on the main actor. Nothing is requested until `refresh()`.
    init(onFix: @escaping @MainActor (GeoPoint) -> Void, onState: @escaping @MainActor (HomeLocatorState) -> Void) {
        self.onFix = onFix
        self.onState = onState
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    /// Requests a new position, or Location access first when it was never asked for.
    func refresh() {
        switch manager.authorizationStatus {
        case .notDetermined:
            onState(.notDetermined)
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways:
            // A position already shown stays until the new one arrives.
            onState(located ? .located : .locating)
            manager.requestLocation()
        default:
            onState(.denied)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            // The prompt is still up while the status is undetermined; a request now would only fail.
            guard self.manager.authorizationStatus != .notDetermined else { return }
            self.refresh()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last, last.horizontalAccuracy >= 0 else { return }
        let point = HomeLocation.coarse(latitude: last.coordinate.latitude, longitude: last.coordinate.longitude)
        Task { @MainActor in
            self.located = true
            self.onFix(point)
            self.onState(.located)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let code = (error as? CLError)?.code
        let message = error.localizedText
        Task { @MainActor in
            switch code {
            case .denied?: self.onState(.denied)
            // Location Services found nothing yet; keep the last position, if there is one.
            case .locationUnknown?: self.onState(self.located ? .located : .failed(String(localized: "No position found yet")))
            default: self.onState(self.located ? .located : .failed(message))
            }
        }
    }
}
