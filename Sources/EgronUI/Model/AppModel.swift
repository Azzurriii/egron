import Foundation
import AppKit
import Observation
import EgronCore
import os

/// The one object screens talk to. It owns the `Store`, the `FilterBackend` and the rule engine configuration,
/// and exposes everything the UI shows as synchronous, observable state.
///
/// * **Reading**: all properties and query methods are synchronous (safe to call in `body` and in `#Preview`).
/// * **Writing**: mutation methods update state immediately, then persist and push the configuration to the
///   backend asynchronously (ordered, single writer). Screens never touch the store or the backend.
/// * **Isolation**: `@MainActor` (module default). Backend streams are consumed on the main actor.
///
/// Create with `AppModel.live()` in the app, `AppModel.preview` in `#Preview`.
@MainActor @Observable
public final class AppModel {
    // MARK: - Data (read-only for screens; change through the mutation methods)

    /// All rules, every group. Use `rules(in:)` for display order.
    public internal(set) var rules: [Rule] = [] { didSet { analysisRevision &+= 1 } }
    public internal(set) var groups: [RuleGroup] = [] { didSet { analysisRevision &+= 1 } }
    public internal(set) var appGroups: [AppGroup] = [] { didSet { analysisRevision &+= 1 } }
    public internal(set) var profiles: [Profile] = []
    public internal(set) var blocklists: [Blocklist] = []
    /// Flow records, newest activity first (`lastSeen` descending, then `id`). Brought up to date about once a second
    /// while the app runs, and only when a flow changed.
    public internal(set) var connections: [Connection] = []
    /// Connections waiting for an answer, oldest first, de-duplicated by the injected `AlertQueueing`.
    /// Empty when no queue is injected.
    public var pendingAlerts: [PendingAlert] { alertQueue?.alerts ?? [] }
    /// Index into `pendingAlerts` of the alert the panel shows ("1 of N" is `alertIndex + 1`).
    public var alertIndex: Int { alertQueue?.currentIndex ?? 0 }

    // MARK: - Filter state

    /// The honest state of the filter. Show `status.text` verbatim.
    public internal(set) var status: FilterStatus = .unavailable(reason: "Filter extension not installed")
    /// What the user wants (the menu bar switch). The backend reports whether it really happened in `status`.
    public internal(set) var filterEnabled = true
    /// How unknown connections are handled.
    public internal(set) var mode: OperatingMode = .alert
    public internal(set) var activeProfileID: UUID?
    /// The network the Mac is on, for automatic profile switching.
    public internal(set) var network = NetworkContext()
    /// Approximate location of this Mac for the map ("You"). `nil` when unknown.
    public internal(set) var homeLocation: GeoLocation?
    /// Offline country outlines and label points for the Map screen (Natural Earth, bundled). Empty until the app
    /// shell loads it; screens must show an empty state when `worldMap.isEmpty`.
    public var worldMap: WorldMap = .empty
    /// Called after settings are loaded and after every change, so the app shell can reconfigure the backend.
    @ObservationIgnored public var onSettingsChanged: ((AppSettings) -> Void)?
    /// Description of the GeoIP database in use ("DBIP-Country-Lite, November 2026"), or `nil` when none is loaded.
    public var geoDatabaseDescription: String?
    /// Sets where "You" is drawn on the map. The app shell derives it from the system region; nothing is looked up online.
    public func setHomeLocation(_ location: GeoLocation?) { homeLocation = location }
    public internal(set) var settings = AppSettings()

    // MARK: - Live traffic

    /// Bytes per second received / sent across all apps, last second.
    public internal(set) var liveInRate: Double = 0
    public internal(set) var liveOutRate: Double = 0
    /// Total bytes per second per application id, last second (for "Most Active Now").
    public internal(set) var appRates: [String: Double] = [:]
    /// Bucketed history. Prefer `trafficSeries(for:)` / `trafficReport(...)`, which refresh observers once a second
    /// (the ledger itself changes on every sample and is not observed).
    @ObservationIgnored public internal(set) var ledger = TrafficLedger() { didSet { dataVersion &+= 1 } }
    /// Bumped by the once-a-second tick when traffic or flows changed, or when the 10-second history bucket rolled
    /// over (the charts' windows slide with the clock). Reading a traffic query in a view body subscribes the view
    /// to this, so charts and reports refresh without any polling in the view, and an idle second redraws nothing.
    public internal(set) var trafficRevision = 0
    /// Whether macOS lets Egron read the Wi-Fi network name (it needs Location access; see `requestWiFiNameAccess()`).
    public internal(set) var wifiNameAccess: WiFiNameAccess = .notDetermined
    /// Description of the login-item state the system reports (see `setLaunchAtLogin`).
    public internal(set) var loginItemStatus: LoginItemStatus = .disabled

    // MARK: - UI state (screens may bind to these)

    /// The visible section.
    public var route: Route = .networkMonitor
    /// Text of the toolbar search field (shared by the screens that support search). It is cleared when the user
    /// switches section (`select(_:)`, `navigate(to:)` without a search term) and set by `navigate(to:search:)`.
    public var searchText = ""
    /// Increment to focus the toolbar search field (⌘F).
    public var searchFocusToken = 0
    public var selectedConnectionID: String?
    public var selectedRuleID: UUID?
    public var selectedProfileID: UUID?
    public var selectedBlocklistID: UUID?
    public var selectedCountryCode: String?
    /// Range of the Network Monitor strip and list.
    /// Ranges longer than 24 hours need Egron Pro; without it any setter falls back to the last 24 hours.
    public var monitorRange: TrafficRange = .h1 { didSet { if !isRangeAvailable(monitorRange) { monitorRange = .h24 } } }
    /// Network Monitor filters (rule, activity, direction, protocol). Kept here so they survive leaving the screen;
    /// "Show all" in the menu bar sets the rule filter to denied only (`showDeniedInMonitor()`).
    public var monitorFilter = MonitorFilter()
    /// How the Network Monitor groups its rows.
    public var monitorGrouping: ConnectionGrouping = .apps
    /// Ids of the Network Monitor group rows that are expanded.
    public var monitorExpanded: Set<String> = []
    /// Non-nil while the rule editor sheet is presented (`RootView` presents it).
    public var ruleEditorRequest: RuleEditorRequest?
    /// Set when an operation failed in a way the user should hear about (`RootView` shows it).
    public var lastError: ModelError?
    /// Egron Pro license state (see `AppModel+License.swift`). `.notRequired` unless the app shell enabled licensing.
    public internal(set) var license: LicenseState = .notRequired
    /// True while a license is being activated, re-checked or deactivated.
    public internal(set) var licenseBusy = false
    /// Non-nil while the "Egron Pro" sheet is presented for a locked feature (`RootView` presents it).
    public var proPrompt: ProFeature?
    /// False until persisted state has been loaded (only `live()` models start unloaded).
    public internal(set) var isLoaded = false
    /// Opens (or fronts) the main window so the menu bar and alerts can show it. Installed by `MenuBarLabel`,
    /// `MenuBarContent` or `installWindowOpener(_:)`; none of them needs the main window to exist yet.
    @ObservationIgnored public var windowOpener: (@MainActor () -> Void)?

    // MARK: - Internals (module-visible for the extensions in sibling files)

    /// Injected collaborators. All optional: with no backend the status is `.unavailable` and no events ever arrive.
    @ObservationIgnored let backend: (any FilterBackend)?
    @ObservationIgnored let evaluator: (any RuleEvaluating)?
    @ObservationIgnored let geoIP: (any GeoIPResolving)?
    @ObservationIgnored let alertQueue: (any AlertQueueing)?
    @ObservationIgnored let store: Store
    @ObservationIgnored var appInstalled: @Sendable (AppRef) -> Bool = RuleAnalyzer.defaultAppInstalled
    @ObservationIgnored var flows: [String: Connection] = [:]
    @ObservationIgnored var dirtyFlowIDs: Set<String> = []
    @ObservationIgnored var dirtyRuleIDs: Set<UUID> = []
    @ObservationIgnored var dirtyBlocklistIDs: Set<UUID> = []
    /// Flows changed since `connections` was last brought up to date (see `refreshConnections()`).
    @ObservationIgnored var flowChanges = FlowChanges()
    /// Bumped whenever rules, groups or app groups change; keys the Tidy Up / explanation caches.
    @ObservationIgnored var analysisRevision = 0
    @ObservationIgnored var analysisCache = AnalysisCache()
    /// Bumped whenever flows or the ledger change; keys the traffic report cache.
    @ObservationIgnored var dataVersion = 0
    @ObservationIgnored var trafficCache = TrafficCache()
    @ObservationIgnored var reevaluation: Task<Void, Never>?
    @ObservationIgnored var verdictsStale = false
    /// True once the user has been told the alert queue is full, until it has room again.
    @ObservationIgnored var overflowNoticed = false
    /// Plays the "new alert" sound; replaced in tests.
    @ObservationIgnored var alertSound: @MainActor () -> Void = { NSSound.beep() }
    /// When the alert sound last played. A burst of new alerts (Alert mode just turned on) plays it once.
    @ObservationIgnored var lastAlertSoundAt: Date = .distantPast
    static let alertSoundInterval: TimeInterval = 2
    /// Reads and changes the system's login-item registration; replaced in tests.
    @ObservationIgnored var loginItem: any LoginItemControlling = SystemLoginItem()
    /// Activates and re-checks license keys; `nil` when licensing is not enabled (source builds, tests, previews).
    @ObservationIgnored var licenseService: (any LicenseService)?
    @ObservationIgnored var licenseVault: (any LicenseVault)?
    @ObservationIgnored var monitorExpansionSeeded = false
    /// Watches the network for automatic profile switching; tests turn it off.
    @ObservationIgnored var watchesNetwork = true
    @ObservationIgnored var networkWatcher: NetworkWatcher?
    @ObservationIgnored var networkReported = false
    /// Start of the local day `blockedToday` currently counts (seconds since 1970).
    @ObservationIgnored var blockedTodayStart: Int?
    /// The wall clock used for the daily counters; replaced in tests.
    @ObservationIgnored var clock: () -> Date = { Date() }
    @ObservationIgnored var accumulatedIn: Double = 0
    @ObservationIgnored var accumulatedOut: Double = 0
    @ObservationIgnored var accumulatedByApp: [String: Double] = [:]
    @ObservationIgnored var lastTick = Date()
    /// `dataVersion` and the 10-second history bucket the last tick published to the traffic views.
    @ObservationIgnored var tickedDataVersion = -1
    @ObservationIgnored var tickedBucket = -1
    @ObservationIgnored var started = false
    @ObservationIgnored var tasks: [Task<Void, Never>] = []
    @ObservationIgnored var persistence: AsyncStream<PersistOp>.Continuation
    @ObservationIgnored var persistenceWriter: Task<Void, Never>?
    @ObservationIgnored let log = Logger(subsystem: "io.egron.app", category: "model")

    // MARK: - Construction

    /// Builds a model around a store and optional collaborators:
    /// * `backend`: source of status, flows, traffic and alerts (`nil` → status `.unavailable("Filter extension not installed")`);
    /// * `evaluator`: answers `evaluate(_:)` ("what would happen?");
    /// * `geoIP`: fills in `Endpoint.geo` for flows that arrive without a location;
    /// * `alertQueue`: the pending-alert queue (`nil` → `pendingAlerts` is always empty).
    /// The app target composes the real implementations. `start()` loads persisted state.
    public init(store: Store, backend: (any FilterBackend)? = nil, evaluator: (any RuleEvaluating)? = nil,
                geoIP: (any GeoIPResolving)? = nil, alertQueue: (any AlertQueueing)? = nil) {
        self.store = store
        self.backend = backend
        self.evaluator = evaluator
        self.geoIP = geoIP
        self.alertQueue = alertQueue
        let (stream, continuation) = AsyncStream<PersistOp>.makeStream(bufferingPolicy: .unbounded)
        self.persistence = continuation
        self.persistenceWriter = Task { [weak self] in
            for await op in stream {
                guard let store = self?.store else { break }
                do { try await op.apply(to: store) }
                catch { self?.persistenceFailed(error) }
            }
        }
    }

    /// The model the app runs: persistent store at `~/Library/Application Support/Egron/egron.sqlite`.
    /// If the database cannot be opened the model falls back to memory and reports it through `lastError`.
    static let lastRouteKey = "lastRoute"

    public static func live(backend: (any FilterBackend)? = nil, evaluator: (any RuleEvaluating)? = nil,
                            geoIP: (any GeoIPResolving)? = nil, alertQueue: (any AlertQueueing)? = nil) -> AppModel {
        var startupError: ModelError?
        let store: Store
        do { store = try Store(location: .file(Store.defaultURL())) }
        catch {
            startupError = ModelError(title: "Can’t open the Egron database",
                                      message: "Changes will not be saved. \(error.localizedDescription)")
            // Opening an in-memory database cannot fail in practice.
            store = (try? Store(location: .memory)) ?? { fatalError("in-memory SQLite unavailable") }()
        }
        let model = AppModel(store: store, backend: backend, evaluator: evaluator, geoIP: geoIP, alertQueue: alertQueue)
        // Reopen the section that was on screen last time.
        if let raw = UserDefaults.standard.string(forKey: lastRouteKey), let last = Route(rawValue: raw) { model.route = last }
        model.lastError = startupError
        return model
    }

    /// An empty, already-loaded model with an in-memory store, for `#Preview` blocks. Contains the default
    /// rule group and profile only; there is no sample data.
    public static var preview: AppModel {
        let store = (try? Store(location: .memory)) ?? { fatalError("in-memory SQLite unavailable") }()
        let model = AppModel(store: store)
        model.bootstrapDefaults()
        model.isLoaded = true
        return model
    }
}

// MARK: - Derived state

extension AppModel {
    /// The active profile, if any.
    public var activeProfile: Profile? { profiles.first { $0.id == activeProfileID } }

    /// "Filter active", "Filter unavailable: Filter extension not installed", ... Never claims more than the backend reports.
    public var statusText: String { status.text }

    /// "Alert Mode, Profile “Home”"
    public var statusSubtitle: String {
        var s = mode.longTitle
        if let p = activeProfile { s += ", Profile “\(p.name)”" }
        return s
    }

    /// The text for the menu bar header: "Filter active, Alert Mode" or the honest status ("Protection is off" while the
    /// switch is off). Short enough for two lines, so the panel never changes height.
    public var menuBarStatusText: String {
        if status == .active && !filterEnabled { return "Protection is off" }
        return status.isFiltering ? "\(status.text), \(mode.longTitle)" : status.text
    }

    /// Sidebar badge and header count: flow rows (app + server) active in `monitorRange`.
    public var connectionCount: Int { connectionsSince(Date().addingTimeInterval(-monitorRange.duration)).count }
    public var ruleCount: Int { rules.count }

    /// The alert the panel shows, or `nil` when the queue is empty.
    public var currentAlert: PendingAlert? {
        pendingAlerts.indices.contains(alertIndex) ? pendingAlerts[alertIndex] : nil
    }

    /// Configuration pushed to the backend (also usable for local what-if evaluation).
    public var engineConfiguration: RuleEngine.Configuration {
        RuleEngine.Configuration(rules: rules, groups: groups, blocklists: blocklists, appGroups: appGroups,
                                 profile: activeProfile, mode: mode, filterEnabled: filterEnabled)
    }

    /// Evaluates a hypothetical flow against the current configuration ("what would happen?").
    /// `nil` when no evaluator was injected.
    public func evaluate(_ flow: FlowDescriptor, now: Date = Date()) -> Verdict? {
        evaluator?.evaluate(flow, configuration: engineConfiguration, now: now)
    }
}

// MARK: - Persistence pipeline

enum PersistOp: Sendable {
    case rules([Rule]), deleteRules([UUID])
    case groups([RuleGroup]), deleteGroup(UUID)
    case appGroups([AppGroup]), deleteAppGroup(UUID)
    case profiles([Profile]), deleteProfile(UUID)
    case blocklist(Blocklist, withEntries: Bool), deleteBlocklist(UUID)
    case connections([Connection])
    case traffic([TrafficLedger.Row])
    case apps([AppIdentity])
    case setting(String, String)
    case appSettings(AppSettings)
    case clearHistory
    case prune(now: Date, retentionDays: Int, cutoffs: [TrafficResolution: Int])
    case replaceRules(groups: [RuleGroup], rules: [Rule])
    case barrier(CheckedContinuation<Void, Never>)

    func apply(to store: Store) async throws {
        switch self {
        case .rules(let r): try await store.save(rules: r)
        case .deleteRules(let ids): try await store.deleteRules(ids: ids)
        case .groups(let g): try await store.save(groups: g)
        case .deleteGroup(let id): try await store.deleteGroup(id: id)
        case .appGroups(let g): try await store.save(appGroups: g)
        case .deleteAppGroup(let id): try await store.deleteAppGroup(id: id)
        case .profiles(let p): try await store.save(profiles: p)
        case .deleteProfile(let id): try await store.deleteProfile(id: id)
        case .blocklist(let b, let withEntries): try await store.save(blocklist: b, replacingEntries: withEntries)
        case .deleteBlocklist(let id): try await store.deleteBlocklist(id: id)
        case .connections(let c): try await store.save(connections: c)
        case .traffic(let rows): try await store.save(trafficRows: rows)
        case .apps(let a): try await store.saveApps(a)
        case .setting(let k, let v): try await store.setSetting(k, v)
        case .appSettings(let s): try await store.saveAppSettings(s)
        case .clearHistory: try await store.clearHistory()
        case .prune(let now, let days, let cutoffs): try await store.pruneHistory(now: now, connectionRetentionDays: days, ledgerCutoffs: cutoffs)
        case .replaceRules(let g, let r): try await store.replaceRules(groups: g, rules: r)
        case .barrier(let c): c.resume()
        }
    }
}

extension AppModel {
    func persist(_ op: PersistOp) { persistence.yield(op) }

    func persistenceFailed(_ error: Error) {
        log.error("persistence failed: \(String(describing: error), privacy: .public)")
        lastError = ModelError(title: "Couldn’t save changes", message: error.localizedDescription)
    }

    /// Waits until everything queued so far has been written. For tests and orderly shutdown.
    public func flushPersistence() async {
        await settleVerdicts()
        flushDirtyState()
        await withCheckedContinuation { persist(.barrier($0)) }
    }

    /// Queues dirty flows, rule statistics and traffic buckets.
    func flushDirtyState() {
        if !dirtyFlowIDs.isEmpty {
            persist(.connections(dirtyFlowIDs.compactMap { flows[$0] }))
            dirtyFlowIDs.removeAll()
        }
        if !dirtyRuleIDs.isEmpty {
            let changed = rules.filter { dirtyRuleIDs.contains($0.id) }
            persist(.rules(changed))
            dirtyRuleIDs.removeAll()
        }
        for id in dirtyBlocklistIDs { if let b = blocklists.first(where: { $0.id == id }) { persist(.blocklist(b, withEntries: false)) } }
        dirtyBlocklistIDs.removeAll()
        if ledger.hasDirtyRows {
            persist(.traffic(ledger.takeDirty()))
            persist(.apps(Array(ledger.apps.values)))
        }
    }
}
