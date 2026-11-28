import Foundation
import ServiceManagement

public enum LoginItemStatus: Sendable, Hashable {
    case enabled, disabled
    /// Registered, but the user still has to allow it in System Settings > General > Login Items.
    case requiresApproval

    public var isOn: Bool { self != .disabled }
}

/// The system's login-item registration. `AppModel` is the only caller; tests substitute a fake.
protocol LoginItemControlling {
    var status: LoginItemStatus { get }
    func setEnabled(_ enabled: Bool) throws
    func openSystemSettings()
}

struct SystemLoginItem: LoginItemControlling {
    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        default: .disabled
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
