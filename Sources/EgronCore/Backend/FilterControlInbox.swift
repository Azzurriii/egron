import Foundation

/// The settings the app sends to the filter extension, held until the filter is ready to use them.
///
/// The extension's XPC listener is up as soon as its process launches, but `startFilter` (which installs the code
/// that applies settings) runs a little later. An app that connects in between, as it does right after an update or
/// a first install, would otherwise have its configuration and on/off state acknowledged and dropped, leaving the
/// filter on the older copy it loads from disk. The latest of each is kept here and handed over by `attach`, after
/// that saved copy, so the app's settings win.
///
/// Delivery happens under the lock, so a value received while `attach` hands over the held ones can never be
/// overtaken by an older one.
public final class FilterControlInbox: @unchecked Sendable {
    public typealias ConfigurationHandler = @Sendable (FilterConfiguration) -> Void
    public typealias EnabledHandler = @Sendable (Bool) -> Void

    private let lock = NSLock()
    private var heldConfiguration: FilterConfiguration?
    private var heldEnabled: Bool?
    private var onConfiguration: ConfigurationHandler?
    private var onEnabled: EnabledHandler?

    public init() {}

    public func receive(_ configuration: FilterConfiguration) {
        lock.withLock {
            if let onConfiguration { onConfiguration(configuration) } else { heldConfiguration = configuration }
        }
    }

    public func receive(enabled: Bool) {
        lock.withLock {
            if let onEnabled { onEnabled(enabled) } else { heldEnabled = enabled }
        }
    }

    /// Installs the handlers and delivers whatever arrived before them.
    public func attach(onConfiguration: @escaping ConfigurationHandler, onEnabled: @escaping EnabledHandler) {
        lock.withLock {
            self.onConfiguration = onConfiguration
            self.onEnabled = onEnabled
            if let held = heldConfiguration { onConfiguration(held) }
            if let held = heldEnabled { onEnabled(held) }
            heldConfiguration = nil
            heldEnabled = nil
        }
    }
}
