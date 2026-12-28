import Foundation
@preconcurrency import NetworkExtension
import SystemExtensions
import EgronCore
import os

/// Activates the content-filter system extension, enables its filter configuration and talks to it over XPC.
///
/// Status is `.active` only after the extension is installed, the configuration is enabled and the XPC handshake
/// succeeded; otherwise it is `.unavailable` with the reason.
final class NetworkExtensionBackend: NSObject, FilterBackend, OSSystemExtensionRequestDelegate, FilterAppXPC, @unchecked Sendable {
    let id = "network-extension"
    let statusStream: AsyncStream<FilterStatus>
    let connectionEvents: AsyncStream<ConnectionEvent>
    let trafficSamples: AsyncStream<TrafficSampleEvent>
    let pendingAlerts: AsyncStream<PendingAlert>
    let encryptedDNSStatus: AsyncStream<EncryptedDNSStatus>
    let setupIssues: AsyncStream<FilterSetupIssue?>

    private let status: AsyncStream<FilterStatus>.Continuation
    private let dnsStatus: AsyncStream<EncryptedDNSStatus>.Continuation
    private let events: AsyncStream<ConnectionEvent>.Continuation
    private let traffic: AsyncStream<TrafficSampleEvent>.Continuation
    private let alerts: AsyncStream<PendingAlert>.Continuation
    private let issues: AsyncStream<FilterSetupIssue?>.Continuation
    private let log = Logger(subsystem: FilterIPC.appBundleID, category: "extension")
    private let queue = DispatchQueue(label: FilterIPC.appBundleID + ".extension")

    private var connection: NSXPCConnection?
    private var started = false
    private var activated = false
    private var wantsEnabled = true
    /// The content filter's configuration was saved enabled. The XPC handshake alone does not prove the filter runs:
    /// the DNS proxy keeps the extension running too.
    private var filterEnabledInSystem = false
    private var filterObserver: NSObjectProtocol?
    private var lastConfiguration: FilterConfiguration?
    /// What encrypted DNS should do; `nil` is off. Applied once the extension is activated.
    private var wantedDNS: EncryptedDNSConfiguration?
    /// The model has said what encrypted DNS should do. Until then `wantedDNS == nil` does not mean off, and a proxy
    /// left running must not be turned off.
    private var dnsWantKnown = false
    private var dnsObserver: NSObjectProtocol?
    /// The system's DNS proxy setting is on for Egron, as far as this process knows.
    private var dnsProxyOn = false
    /// Which blocklist contents the extension was sent on the current connection.
    private var shipping = BlocklistShipping()
    private var reconnectDelay: TimeInterval = 1

    override init() {
        (statusStream, status) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(8))
        (connectionEvents, events) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(20_000))
        (trafficSamples, traffic) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(20_000))
        (pendingAlerts, alerts) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1_000))
        (encryptedDNSStatus, dnsStatus) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(8))
        (setupIssues, issues) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(8))
        super.init()
    }

    /// True when this build embeds the filter extension (Xcode builds do, SwiftPM builds do not).
    static var extensionIsEmbedded: Bool { FileManager.default.fileExists(atPath: embeddedExtensionURL.path) }

    private static var embeddedExtensionURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions/\(FilterIPC.extensionBundleID).systemextension")
    }

    /// The Mach service of the extension this build embeds, which is the one the system runs after activation.
    static let machServiceName: String? = FilterIPC.machServiceName(extensionInfo: Bundle(url: embeddedExtensionURL)?.infoDictionary)

    /// Team identifier this app is signed with (`nil` for ad-hoc builds).
    static let teamID: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    /// What the extension at the other end of an XPC connection must be signed as: this build's, by this app's team.
    static var extensionCodeRequirement: String? {
        teamID.map { "anchor apple generic and identifier \"\(FilterIPC.extensionBundleID)\" and certificate leaf[subject.OU] = \"\($0)\"" }
    }

    // MARK: - FilterBackend

    func start() async {
        queue.async {
            guard !self.started else { return }
            self.started = true
            guard Self.extensionIsEmbedded else {
                self.status.yield(.unavailable(reason: String(localized: "The filter extension is not part of this build")))
                return
            }
            guard Self.teamID != nil else {
                self.status.yield(.unavailable(reason: String(localized: "This build is not signed by a developer team")))
                return
            }
            self.status.yield(.unavailable(reason: String(localized: "The filter extension has not been set up yet")))
        }
    }

    /// Submits the activation request, which shows macOS's prompts on a new install. The model holds it back while
    /// first-run setup explains them, and calls it again when the user asks to enable the filter: once the extension
    /// is activated, that saves the filter configuration again, which asks again if it was refused.
    func activate() async {
        queue.async {
            guard self.started, Self.extensionIsEmbedded, Self.teamID != nil else { return }
            if self.activated {
                if !(self.filterEnabledInSystem && self.connection != nil) { self.setFilterConfiguration(enabled: self.wantsEnabled) }
                return
            }
            self.status.yield(.unavailable(reason: String(localized: "Installing the filter extension…")))
            let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: FilterIPC.extensionBundleID, queue: self.queue)
            request.delegate = self
            OSSystemExtensionManager.shared.submitRequest(request)
        }
    }

    func stop() async {
        queue.async {
            self.started = false
            self.activated = false
            self.connection?.invalidate()
            self.connection = nil
        }
    }

    /// Returns once the extension has answered, or after two seconds, so quitting can wait for a last change.
    func apply(configuration: FilterConfiguration) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let pending = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: continuation)
            let finish: @Sendable () -> Void = { pending.withLock { $0.take() }?.resume() }
            queue.async {
                self.lastConfiguration = configuration
                self.sendConfiguration(finished: finish)
            }
            queue.asyncAfter(deadline: .now() + 2, execute: finish)
        }
    }

    /// Sends the latest configuration, with only the blocklist contents the extension has not been sent, and calls
    /// `finished` when the extension has answered or nothing could be sent. Call on `queue`.
    private func sendConfiguration(retrying: Bool = true, finished: @escaping @Sendable () -> Void = {}) {
        guard let configuration = lastConfiguration, let provider = proxy(),
              let data = FilterIPC.encode(shipping.update(for: configuration)) else { finished(); return }
        provider.apply(configuration: data) { [weak self, log] accepted in
            guard !accepted, let backend = self else { finished(); return }
            guard retrying else {
                log.error("the filter extension rejected the configuration")
                finished()
                return
            }
            // The extension is missing a list (it was reinstalled, or its files were removed): send every list again.
            backend.queue.async {
                backend.shipping.reset()
                backend.sendConfiguration(retrying: false, finished: finished)
            }
        }
    }

    func setEnabled(_ enabled: Bool) async {
        queue.async {
            self.wantsEnabled = enabled
            // Before activation finishes, the value is applied by `didFinishWithResult`.
            guard self.activated else { return }
            self.setFilterConfiguration(enabled: enabled)
        }
    }

    func resolve(alert: PendingAlert, decision: AlertDecision) async {
        queue.async { self.proxy()?.resolve(alertID: alert.id.uuidString, allow: decision.action == .allow, origin: decision.origin.rawValue) }
    }

    func apply(encryptedDNS: EncryptedDNSConfiguration?) async {
        queue.async {
            self.wantedDNS = encryptedDNS
            self.dnsWantKnown = true
            if encryptedDNS != nil {
                guard Self.extensionIsEmbedded, Self.teamID != nil else {
                    self.dnsStatus.yield(.unavailable(String(localized: "Needs the filter extension, which this build does not have")))
                    return
                }
            }
            // Before activation finishes, the value is applied by `didFinishWithResult`.
            guard self.activated else {
                if encryptedDNS != nil { self.dnsStatus.yield(.unavailable(String(localized: "Waiting for the filter extension to be allowed"))) }
                return
            }
            self.setDNSProxy()
        }
    }

    // MARK: - System extension activation

    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        issues.yield(.needsApproval)
        status.yield(.unavailable(reason: String(localized: "Allow “Egron” in System Settings › General › Login Items & Extensions › Network Extensions")))
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        guard result == .completed else {
            status.yield(.unavailable(reason: String(localized: "Restart your Mac to finish installing the filter extension")))
            return
        }
        activated = true
        setFilterConfiguration(enabled: wantsEnabled)
        // Otherwise `apply(encryptedDNS:)` sets the DNS proxy once it is called.
        if dnsWantKnown { setDNSProxy() }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        log.error("activation failed: \(error.localizedDescription, privacy: .public)")
        if (error as? OSSystemExtensionError)?.code == .unsupportedParentBundleLocation { issues.yield(.notInApplications) }
        status.yield(.unavailable(reason: String(localized: "The filter extension could not be installed (\(error.localizedDescription))")))
    }

    // MARK: - Filter configuration

    private func setFilterConfiguration(enabled: Bool) {
        let manager = NEFilterManager.shared()
        manager.loadFromPreferences { [weak self] error in
            guard let self else { return }
            if let error { self.fail("The filter configuration could not be read", error); return }
            if manager.providerConfiguration == nil {
                let config = NEFilterProviderConfiguration()
                config.filterSockets = true
                config.filterPackets = false
                manager.providerConfiguration = config
                manager.localizedDescription = "Egron"
            }
            manager.isEnabled = enabled
            manager.saveToPreferences { error in
                if let error {
                    self.queue.async { self.filterEnabledInSystem = false }
                    if (error as NSError).domain == NEFilterErrorDomain,
                       (error as NSError).code == NEFilterManagerError.configurationPermissionDenied.rawValue {
                        self.issues.yield(.filterNotAllowed)
                    }
                    self.fail("The filter was not allowed in System Settings", error)
                    return
                }
                self.queue.async {
                    self.filterEnabledInSystem = enabled
                    self.observeFilterChanges()
                    if enabled {
                        self.connect()
                    } else if self.wantedDNS != nil, self.dnsProxyOn {
                        // The DNS proxy keeps the extension running: stay connected to it.
                        self.proxy()?.setEnabled(false) { _ in }
                        if self.connection == nil { self.connect() }
                        self.status.yield(.off)
                    } else {
                        // The system stops the extension when its filter is disabled.
                        self.connection?.invalidate()
                        self.connection = nil
                        self.status.yield(.off)
                    }
                }
            }
        }
    }

    private func fail(_ message: LocalizedStringResource, _ error: Error) {
        log.error("\(message.key, privacy: .public): \(error.localizedDescription, privacy: .public)")
        status.yield(.unavailable(reason: Self.reason(message, error)))
    }

    // MARK: - XPC

    private func connect() {
        guard started, let requirement = Self.extensionCodeRequirement else { return }
        guard let name = Self.machServiceName else {
            status.yield(.unavailable(reason: String(localized: "The filter extension in this build has no service name")))
            return
        }
        connection?.invalidate()
        let c = NSXPCConnection(machServiceName: name, options: [])
        c.remoteObjectInterface = NSXPCInterface(with: FilterProviderXPC.self)
        c.exportedInterface = NSXPCInterface(with: FilterAppXPC.self)
        c.exportedObject = self
        c.setCodeSigningRequirement(requirement)
        let token = ObjectIdentifier(c)
        let lost: @Sendable () -> Void = { [weak self] in
            guard let backend = self else { return }
            backend.queue.async { backend.connectionLost(token) }
        }
        c.invalidationHandler = lost
        c.interruptionHandler = lost
        connection = c
        c.resume()
        guard let provider = proxy() else { return }
        provider.register { [weak self] _ in
            guard let backend = self else { return }
            backend.queue.async { backend.registered() }
        }
    }

    private func connectionLost(_ token: ObjectIdentifier) {
        guard let current = connection, ObjectIdentifier(current) == token else { return }
        connection = nil
        guard started, wantsEnabled || (wantedDNS != nil && dnsProxyOn) else { return }
        // With the filter off the connection only serves the DNS proxy: the filter's status stays off.
        if wantsEnabled { status.yield(.unavailable(reason: String(localized: "Lost contact with the filter extension; reconnecting"))) }
        let delay = reconnectDelay
        reconnectDelay = min(delay * 2, 30)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let backend = self else { return }
            if backend.connection == nil { backend.connect() }
        }
    }

    private func registered() {
        reconnectDelay = 1
        // A new connection may reach a new extension process: it gets every list again.
        shipping.reset()
        sendConfiguration()
        sendDNSConfiguration()
        proxy()?.setEnabled(wantsEnabled) { _ in }
        if !wantsEnabled {
            status.yield(.off)
        } else if filterEnabledInSystem {
            issues.yield(nil)
            status.yield(.active)
        }
    }

    /// The filter can be turned off in System Settings while the DNS proxy keeps the extension, and the
    /// connection to it, running.
    private func observeFilterChanges() {
        guard filterObserver == nil else { return }
        filterObserver = NotificationCenter.default.addObserver(forName: .NEFilterConfigurationDidChange, object: nil, queue: nil) { [weak self] _ in
            let manager = NEFilterManager.shared()
            manager.loadFromPreferences { [weak self] error in
                guard let self, error == nil else { return }
                let enabled = manager.isEnabled
                self.queue.async {
                    guard self.wantsEnabled, enabled != self.filterEnabledInSystem else { return }
                    self.filterEnabledInSystem = enabled
                    if !enabled {
                        self.issues.yield(.filterNotAllowed)
                        self.status.yield(.unavailable(reason: String(localized: "The filter was turned off in System Settings")))
                    } else if self.connection != nil {
                        self.issues.yield(nil)
                        self.status.yield(.active)
                    }
                }
            }
        }
    }

    // MARK: - Encrypted DNS

    /// Sends the DNS proxy its configuration, then turns the system's DNS proxy setting on or off. Call on `queue`.
    private func setDNSProxy() {
        let wanted = wantedDNS
        if wanted != nil { sendDNSConfiguration() }
        observeDNSProxyChanges()
        let manager = NEDNSProxyManager.shared()
        manager.loadFromPreferences { [weak self] error in
            guard let self else { return }
            if let error { self.dnsFailed("The DNS proxy setting could not be read", error); return }
            guard wanted != nil else {
                self.queue.async { self.dnsProxyOn = false }
                guard manager.isEnabled else { return }
                manager.isEnabled = false
                manager.saveToPreferences { [weak self] error in
                    if let error { self?.dnsFailed("The DNS proxy could not be turned off", error) }
                }
                return
            }
            // The configuration travels over XPC, so a proxy already on needs no save.
            guard !manager.isEnabled || manager.providerProtocol?.providerBundleIdentifier != FilterIPC.extensionBundleID else {
                self.queue.async { self.dnsProxyStarted() }
                return
            }
            let proto = NEDNSProxyProviderProtocol()
            proto.providerBundleIdentifier = FilterIPC.extensionBundleID
            manager.providerProtocol = proto
            manager.localizedDescription = "Egron"
            manager.isEnabled = true
            manager.saveToPreferences { [weak self] error in
                guard let self else { return }
                if let error { self.dnsFailed("macOS did not allow the DNS proxy", error); return }
                self.queue.async { self.dnsProxyStarted() }
            }
        }
    }

    /// Call on `queue`.
    private func dnsProxyStarted() {
        if !dnsProxyOn {
            dnsProxyOn = true
            // Replaces an earlier problem until the proxy reports its first lookup. Sending the configuration again
            // after it makes the proxy report its next result, even one it reported before.
            dnsStatus.yield(.starting)
            sendDNSConfiguration()
        }
        // The proxy runs in the extension, which may only now have started.
        if connection == nil { connect() }
    }

    /// Call on `queue`.
    private func sendDNSConfiguration() {
        guard let wanted = wantedDNS, let data = FilterIPC.encode(wanted), let provider = proxy() else { return }
        provider.applyEncryptedDNS(configuration: data) { [log] accepted in
            if !accepted { log.error("the filter extension rejected the DNS configuration") }
        }
    }

    /// macOS allows one DNS proxy: another app turning its own on turns Egron's off.
    private func observeDNSProxyChanges() {
        guard dnsObserver == nil else { return }
        dnsObserver = NotificationCenter.default.addObserver(forName: .NEDNSProxyConfigurationDidChange, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            let manager = NEDNSProxyManager.shared()
            manager.loadFromPreferences { [weak self] error in
                guard let self, error == nil else { return }
                let enabled = manager.isEnabled
                self.queue.async {
                    guard self.wantedDNS != nil else { return }
                    if enabled {
                        // Turned back on in System Settings.
                        self.dnsProxyStarted()
                    } else {
                        self.dnsProxyOn = false
                        self.dnsStatus.yield(.unavailable(String(localized: "The DNS proxy was turned off in System Settings or by another app")))
                    }
                }
            }
        }
    }

    private func dnsFailed(_ message: LocalizedStringResource, _ error: Error) {
        log.error("\(message.key, privacy: .public): \(error.localizedDescription, privacy: .public)")
        dnsStatus.yield(.unavailable(Self.reason(message, error)))
    }

    private static func reason(_ message: LocalizedStringResource, _ error: Error) -> String {
        String(localized: "\(String(localized: message)) (\(error.localizedDescription))", comment: "What went wrong, then the reason macOS gives.")
    }

    private func proxy() -> FilterProviderXPC? {
        connection?.remoteObjectProxyWithErrorHandler { [log] error in
            log.error("XPC error: \(error.localizedDescription, privacy: .public)")
        } as? FilterProviderXPC
    }

    func deliver(events data: Data) {
        guard let batch = FilterIPC.decode([FilterIPC.Event].self, from: data) else { return }
        for event in batch {
            switch event {
            case .opened(let c): events.yield(.opened(c))
            case .traffic(let id, let sent, let received, let at): events.yield(.traffic(id: id, bytesSent: sent, bytesReceived: received, at: at))
            case .closed(let id, let at): events.yield(.closed(id: id, at: at))
            case .sample(let app, let bytesIn, let bytesOut, let at): traffic.yield(TrafficSampleEvent(app: app, at: at, bytesIn: bytesIn, bytesOut: bytesOut))
            case .alert(let alert): alerts.yield(alert)
            case .alertClosed(let id): events.yield(.alertWithdrawn(id: id))
            case .encryptedDNS(let s): dnsStatus.yield(s)
            }
        }
    }
}

/// Uses the filter extension when it is filtering, and read-only observation otherwise.
actor FailoverBackend: FilterBackend {
    nonisolated let id = "failover"
    nonisolated let statusStream: AsyncStream<FilterStatus>
    nonisolated let connectionEvents: AsyncStream<ConnectionEvent>
    nonisolated let trafficSamples: AsyncStream<TrafficSampleEvent>
    nonisolated let pendingAlerts: AsyncStream<PendingAlert>

    private let status: AsyncStream<FilterStatus>.Continuation
    private let events: AsyncStream<ConnectionEvent>.Continuation
    private let traffic: AsyncStream<TrafficSampleEvent>.Continuation
    private let alerts: AsyncStream<PendingAlert>.Continuation

    private let primary: any FilterBackend
    private let fallback: any FilterBackend
    private var usingPrimary = false
    private var fallbackRunning = false
    private var tasks: [Task<Void, Never>] = []
    /// Why the primary is not in use (shown in Settings).
    private(set) var primaryProblem: String?

    init(primary: any FilterBackend, fallback: any FilterBackend) {
        self.primary = primary
        self.fallback = fallback
        (statusStream, status) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(8))
        (connectionEvents, events) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(20_000))
        (trafficSamples, traffic) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(20_000))
        (pendingAlerts, alerts) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1_000))
    }

    func start() async {
        guard tasks.isEmpty else { return }
        let (primary, fallback) = (primary, fallback)
        tasks = [
            Task { for await s in primary.statusStream { await self.primaryStatus(s) } },
            Task { for await e in primary.connectionEvents { self.forward(e, fromPrimary: true) } },
            Task { for await t in primary.trafficSamples { self.forward(t, fromPrimary: true) } },
            Task { for await a in primary.pendingAlerts { self.forward(a) } },
            Task { for await s in fallback.statusStream { self.fallbackStatus(s) } },
            Task { for await e in fallback.connectionEvents { self.forward(e, fromPrimary: false) } },
            Task { for await t in fallback.trafficSamples { self.forward(t, fromPrimary: false) } },
        ]
        await startFallback()
        await primary.start()
    }

    func stop() async {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        await primary.stop()
        await fallback.stop()
        fallbackRunning = false
    }

    func apply(configuration: FilterConfiguration) async {
        await primary.apply(configuration: configuration)
        await fallback.apply(configuration: configuration)
    }

    func setEnabled(_ enabled: Bool) async { await primary.setEnabled(enabled) }

    func resolve(alert: PendingAlert, decision: AlertDecision) async { await primary.resolve(alert: alert, decision: decision) }

    nonisolated var encryptedDNSStatus: AsyncStream<EncryptedDNSStatus> { primary.encryptedDNSStatus }
    nonisolated var setupIssues: AsyncStream<FilterSetupIssue?> { primary.setupIssues }

    func activate() async { await primary.activate() }

    func apply(encryptedDNS: EncryptedDNSConfiguration?) async { await primary.apply(encryptedDNS: encryptedDNS) }

    func problem() -> String? { primaryProblem }

    private func primaryStatus(_ s: FilterStatus) async {
        switch s {
        case .active, .off:
            primaryProblem = nil
            usingPrimary = true
            if fallbackRunning { fallbackRunning = false; await fallback.stop() }
            status.yield(s)
        case .monitoringOnly, .unavailable:
            if case .unavailable(let reason) = s { primaryProblem = reason }
            usingPrimary = false
            await startFallback()
        }
    }

    private func startFallback() async {
        guard !fallbackRunning, !usingPrimary else { return }
        fallbackRunning = true
        await fallback.start()
    }

    private func fallbackStatus(_ s: FilterStatus) { if !usingPrimary { status.yield(s) } }
    private func forward(_ e: ConnectionEvent, fromPrimary: Bool) { if fromPrimary == usingPrimary { events.yield(e) } }
    private func forward(_ t: TrafficSampleEvent, fromPrimary: Bool) { if fromPrimary == usingPrimary { traffic.yield(t) } }
    private func forward(_ a: PendingAlert) { alerts.yield(a) }
}
