import Foundation
import Network
import CoreWLAN
import CoreLocation
import EgronCore

/// Whether macOS lets Egron read the Wi-Fi network name. macOS ties the name to Location access.
public enum WiFiNameAccess: Sendable, Hashable {
    case notDetermined, denied, authorised

    static func from(_ status: CLAuthorizationStatus) -> WiFiNameAccess {
        switch status {
        case .notDetermined: .notDetermined
        case .authorizedAlways: .authorised
        default: .denied
        }
    }
}

/// Reports which network the Mac is on, for automatic profile switching: Ethernet from the system's path monitor and
/// the Wi-Fi name from CoreWLAN, which macOS only gives to apps with Location access. Egron reads only the network
/// name, never the location. It asks for the access only when `requestAccess()` is called (from a button), never
/// at launch, and re-reads the network when the authorisation changes.
final class NetworkWatcher: NSObject, CLLocationManagerDelegate {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "io.egron.network-watcher")
    private let manager = CLLocationManager()
    private let onChange: @MainActor (NetworkContext) -> Void
    private let onAccess: @MainActor (WiFiNameAccess) -> Void
    private var path: NWPath?

    /// Calls `onChange` with the current network, now and after every change, and `onAccess` with the current
    /// authorisation, now and after every change (both on the main actor).
    init(onChange: @escaping @MainActor (NetworkContext) -> Void, onAccess: @escaping @MainActor (WiFiNameAccess) -> Void) {
        self.onChange = onChange
        self.onAccess = onAccess
        super.init()
        manager.delegate = self
        onAccess(WiFiNameAccess.from(manager.authorizationStatus))
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.path = path
                self?.report()
            }
        }
        monitor.start(queue: queue)
    }

    deinit { monitor.cancel() }

    /// Shows the system's Location permission prompt (only while the state is undetermined).
    func requestAccess() { manager.requestWhenInUseAuthorization() }

    private func report() {
        guard let path else { return }
        let authorised = WiFiNameAccess.from(manager.authorizationStatus) == .authorised
        onChange(NetworkContext(ssid: authorised && path.usesInterfaceType(.wifi) ? CWWiFiClient.shared().interface()?.ssid() : nil,
                                isEthernet: path.status == .satisfied && path.usesInterfaceType(.wiredEthernet)))
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            onAccess(WiFiNameAccess.from(status))
            report()
        }
    }
}
