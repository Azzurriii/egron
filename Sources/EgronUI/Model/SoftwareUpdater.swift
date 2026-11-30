import SwiftUI

/// Checks for, downloads and installs new versions of Egron. The app target provides it (Sparkle) in official
/// builds that have an update feed and signing key; everywhere else `AppModel.softwareUpdater` is nil and no
/// update controls are shown.
@MainActor
public protocol SoftwareUpdater: AnyObject {
    /// False while a check is already running.
    var canCheckForUpdates: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    var lastUpdateCheckDate: Date? { get }
    /// Checks now and shows the result, including "you're up to date".
    func checkForUpdates()
}

/// The app menu's "Check for Updates…" item.
public struct CheckForUpdatesButton: View {
    let updater: any SoftwareUpdater

    public init(updater: any SoftwareUpdater) { self.updater = updater }

    public var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
    }
}
