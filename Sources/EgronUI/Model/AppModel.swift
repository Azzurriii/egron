import Foundation
import SQLite3
import AppKit
import SwiftUI
import Observation
import EgronCore
import os

@Observable
final class RuleStats {
    private(set) var count: Int
    private(set) var lastMatch: Date?

    init(_ rule: Rule) {
        count = rule.matchCount
        lastMatch = rule.lastMatchedAt
    }

    func update(_ rule: Rule) {
        count = rule.matchCount
        lastMatch = rule.lastMatchedAt
    }
}

/// The one object screens talk to. It owns the `Store`, the `FilterBackend` and the rule engine configuration,
/// and exposes everything the UI shows as synchronous, observable state.
@MainActor @Observable
public final class AppModel {
    // MARK: - Data

    // Rule edits invalidate the list. Counter writes update the same storage for persistence
    // and exports, but notify only readers of the matching rule's stats.
    @ObservationIgnored private var storedRules: [Rule] = []
    @ObservationIgnored private var statsByID: [UUID: RuleStats] = [:]
    @ObservationIgnored private var ruleIndices: [UUID: Int]?
    @ObservationIgnored var rowCache: (revision: Int, suggestions: [UUID: RuleSuggestionKind], rows: [RuleRow])?
    private var rulesRevision = 0
    private(set) var unusedRuleRevision = 0
    public internal(set) var rules: [Rule] {
        get { _ = rulesRevision; return storedRules }
        _modify {
            rulesRevision &+= 1
            analysisRevision &+= 1
            ruleIndices = nil
            rowCache = nil
            statsByID.removeAll(keepingCapacity: true)
            yield &storedRules
        }
    }

    /// Rebuild lazily after edits, so a bulk import or reorder only pays for one index.
    private func ruleIndex(for id: UUID) -> Int? {
        if ruleIndices == nil {
            var indices = [UUID: Int](minimumCapacity: storedRules.count)
            for i in storedRules.indices { indices[storedRules[i].id] = i }
            ruleIndices = indices
        }
        return ruleIndices?[id]
    }

    func stats(for rule: Rule) -> RuleStats {
        if let stats = statsByID[rule.id] { return stats }
        let stats = RuleStats(rule)
        statsByID[rule.id] = stats
        return stats
    }

    func applyRuleMatches() {
        guard !pendingRuleMatches.isEmpty else { return }
        for (id, match) in pendingRuleMatches {
            guard let i = ruleIndex(for: id) else { continue }
            storedRules[i].matchCount += match.count
            storedRules[i].lastMatchedAt = max(storedRules[i].lastMatchedAt ?? match.at, match.at)
            statsByID[id]?.update(storedRules[i])
            if analysisCache.suggestions != nil, analysisCache.byRule[id] == .unused {
                analysisCache.suggestions = nil
                unusedRuleRevision &+= 1
            }
            dirtyRuleIDs.insert(id)
        }
        pendingRuleMatches.removeAll(keepingCapacity: true)
    }

    public internal(set) var groups: [RuleGroup] = [] { didSet { analysisRevision &+= 1 } }
    public internal(set) var appGroups: [AppGroup] = [] { didSet { analysisRevision &+= 1 } }
    public internal(set) var profiles: [Profile] = [] { didSet { analysisRevision &+= 1 } }
    public internal(set) var blocklists: [Blocklist] = []
    /// Newest activity first (`lastSeen` descending, then `id`). Refreshed at most once a second.
    public internal(set) var connections: [Connection] = []
    public var pendingAlerts: [PendingAlert] { alertQueue?.alerts ?? [] }
    public var alertIndex: Int { alertQueue?.currentIndex ?? 0 }

    // MARK: - Filter state

    public internal(set) var status: FilterStatus = .unavailable(reason: String(localized: "Filter extension not installed")) {
        didSet { if status == .active && oldValue != .active { filterBecameActive() } }
    }
    /// What the user still has to do before the filter extension can filter, as the backend last reported it.
    public internal(set) var filterSetupIssue: FilterSetupIssue?
    /// What the user wants; `status` reports whether it happened.
    public internal(set) var filterEnabled = true
    public internal(set) var lockdown = false
    /// Set while protection is paused; cleared when it ends (`pauseProtection(for:)`).
    public internal(set) var pause: FilterPause?
    /// Lookups go to the network's DNS server until then (Use Network DNS for 5 Minutes); `nil` when they are encrypted.
    public internal(set) var networkDNSUntil: Date?
    /// What the backend last reported about encrypted DNS (see `encryptedDNSStatus` for what to show).
    public internal(set) var reportedEncryptedDNS: EncryptedDNSStatus = .starting
    public internal(set) var mode: OperatingMode = .alert
    public internal(set) var activeProfileID: UUID?
    public internal(set) var network = NetworkContext()
    /// Where "You" is drawn: from the region, Location Services or a pin, as `settings.homeLocationSource` says.
    /// Updated by `refreshHomeLocation()`.
    public internal(set) var homeLocation: GeoLocation?
    public var worldMap: WorldMap = .empty
    public var countryFlags: CountryFlagLibrary = .empty
    /// Finer outlines for a zoomed-in map, loaded on first use from `detailedWorldMapURL`.
    public internal(set) var detailedWorldMap: WorldMap?
    @ObservationIgnored public var detailedWorldMapURL: URL?
    @ObservationIgnored var detailedWorldMapLoading = false
    /// Called after settings load and after every change, so the app shell can reconfigure the backend.
    @ObservationIgnored public var onSettingsChanged: ((AppSettings) -> Void)?
    /// The GeoIP database in use; nil when none could be loaded.
    public internal(set) var geoDatabase: GeoIPLibrary.Info?
    /// When the network (ASN) database in use was built; nil when none could be loaded.
    public internal(set) var networkDatabaseDate: Date?
    public internal(set) var cityDatabaseActivity: CityDatabaseActivity = .idle
    /// Why the last background monthly update failed, until one succeeds.
    public internal(set) var cityDatabaseUpdateError: String?
    public internal(set) var networkDatabaseUpdateError: String?
    /// What Location Services last reported; nil while it is not the chosen source for the map.
    public internal(set) var homeLocationState: HomeLocatorState?
    /// The country of the system region, drawn at its centre. Derived offline; nothing is looked up online.
    public func setRegionHomeLocation(_ location: GeoLocation?) {
        regionHomeLocation = location
        refreshHomeLocation()
    }
    public internal(set) var settings = AppSettings()

    // MARK: - Live traffic

    public internal(set) var liveInRate: Double = 0
    public internal(set) var liveOutRate: Double = 0
    public internal(set) var appRates: [String: Double] = [:]
    var menuBarRate: RatePoint { RatePoint(received: liveInRate, sent: liveOutRate) }
    var activityHistory: [RatePoint] = []
    @ObservationIgnored var pendingMenuBarSamples: [RatePoint] = []
    public internal(set) var speedHistory: [RatePoint] = []
    /// Bucketed history. Not observed because it changes on every sample; read it through `trafficSeries(for:)` and
    /// `trafficReport(...)`, which refresh observers once a second.
    @ObservationIgnored public internal(set) var ledger = TrafficLedger() { didSet { dataVersion &+= 1 } }
    /// Bumped once a second when traffic or flows changed or the 10-second bucket rolled over; traffic queries
    /// read it so views refresh without polling.
    public internal(set) var trafficRevision = 0
    public internal(set) var wifiNameAccess: WiFiNameAccess = .notDetermined
    public internal(set) var loginItemStatus: LoginItemStatus = .disabled
    /// An existing user has not yet been asked whether to turn on the built-in Apple Services group.
    public internal(set) var appleServicesOfferPending = false
    /// An existing user has not yet been asked whether to turn on the built-in Known Trackers list.
    public internal(set) var trackerListOfferPending = false
    var refreshingRuleGroups: Set<UUID> = []
    public internal(set) var refreshingBlocklistIDs: Set<UUID> = []
    /// The setup assistant is open with these steps; `nil` when it is closed.
    public internal(set) var onboardingPlan: OnboardingPlan?
    /// The step the setup assistant shows.
    public internal(set) var onboardingStep: OnboardingStep = .welcome
    /// Egron is being copied to /Applications before it opens from there.
    public internal(set) var movingToApplications = false
    /// The known trackers bundled with the app. Set once at launch, before `start()`; empty in previews and tests
    /// that do not load the bundled file.
    @ObservationIgnored public var trackerCatalog: TrackerCatalog = .empty

    // MARK: - UI state

    public var route: Route = .networkMonitor
    /// Cleared when the section changes; set by `navigate(to:search:)`.
    public var searchText = ""
    public var searchFocusToken = 0
    public var selectedConnectionID: String?
    public var selectedRuleID: UUID?
    /// What the Rules screen lists: every rule, or one group picked under Rules in the sidebar.
    var rulesScope: RulesScope = .all
    /// Creating or renaming a rule group. The main window presents it, so it works from any screen.
    var ruleGroupPrompt: RuleGroupPrompt?
    /// A rule group waiting for the user to confirm its deletion; presented by the main window.
    var ruleGroupToDelete: RuleGroup?
    public var selectedProfileID: UUID?
    public var selectedBlocklistID: UUID?
    public var selectedCountryCode: String? {
        didSet { if selectedCountryCode != oldValue { selectedCityID = nil } }
    }
    /// A city (`GeoLocation.id`) inside `selectedCountryCode`; set after the country.
    public var selectedCityID: String?
    public var monitorRange: TrafficRange = .h1 {
        didSet { if monitorRange != oldValue { timeSelection = nil } }
    }
    /// A span dragged on a traffic chart. The Network Monitor and the Map then list the connections active in it
    /// instead of their trailing range. Cleared when the monitor's range changes.
    public var timeSelection: ClosedRange<Date>?
    public var monitorFilter = MonitorFilter()
    public var monitorGrouping: ConnectionGrouping = .apps
    /// Shown and hidden Network Monitor columns. Search looks at the interface only while its column is shown.
    var monitorColumns = TableColumnCustomization<MonitorRow>()
    public var monitorExpanded: Set<String> = []
    public var ruleEditorRequest: RuleEditorRequest?
    public var lastError: ModelError?
    public internal(set) var license: LicenseState = .notRequired
    public internal(set) var licenseBusy = false
    public var proPrompt: ProFeature?
    public internal(set) var isLoaded = false
    @ObservationIgnored public var windowOpener: (@MainActor () -> Void)?
    /// Opens or fronts the rule editor window. Installed with `windowOpener`.
    @ObservationIgnored public var ruleEditorOpener: (@MainActor () -> Void)?
    /// Set once at launch, before any view reads it; nil when this build has no updater.
    @ObservationIgnored public var softwareUpdater: (any SoftwareUpdater)?
    /// Set once at launch, before any view reads it; nil where Egron cannot uninstall itself.
    @ObservationIgnored public var uninstaller: (any AppUninstaller)?

    // MARK: - Internals

    @ObservationIgnored let backend: (any FilterBackend)?
    @ObservationIgnored let evaluator: (any RuleEvaluating)?
    @ObservationIgnored let geoIP: (any GeoIPResolving)?
    @ObservationIgnored var geoLibrary: GeoIPLibrary?
    @ObservationIgnored var cityDownload: Task<Void, Never>?
    @ObservationIgnored var networkDownload: Task<Void, Never>?
    @ObservationIgnored var lastDatabaseUpdateCheck: Date?
    @ObservationIgnored var locationRefresh: Task<Void, Never>?
    @ObservationIgnored let alertQueue: (any AlertQueueing)?
    @ObservationIgnored let store: Store
    /// A rule that identifies its app by signature keeps matching after the app is moved to another folder.
    @ObservationIgnored var appInstalled: @Sendable (AppRef) -> Bool = { ref in
        if RuleAnalyzer.defaultAppInstalled(ref) { return true }
        guard ref.identifyBy == .signature, let id = ref.bundleID else { return false }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
    }
    @ObservationIgnored var flows: [String: Connection] = [:]
    @ObservationIgnored var dirtyFlowIDs: Set<String> = []
    @ObservationIgnored var dirtyRuleIDs: Set<UUID> = []
    @ObservationIgnored var dirtyBlocklistIDs: Set<UUID> = []
    @ObservationIgnored var flowChanges = FlowChanges()
    /// Matches seen since `applyMatchCounts()` last ran, by rule and by blocklist.
    @ObservationIgnored var pendingRuleMatches: [UUID: (count: Int, at: Date)] = [:]
    @ObservationIgnored var pendingBlocklistMatches: [UUID: Int] = [:]
    @ObservationIgnored var analysisRevision = 0
    @ObservationIgnored var analysisCache = AnalysisCache()
    @ObservationIgnored var connectionQueryCache: (text: String, query: ConnectionQuery)?
    @ObservationIgnored var dataVersion = 0
    @ObservationIgnored var trafficCache = TrafficCache()
    @ObservationIgnored var trackerCache = TrackerReportCache()
    @ObservationIgnored var reevaluation: Task<Void, Never>?
    @ObservationIgnored var verdictsStale = false
    @ObservationIgnored var overflowNoticed = false
    @ObservationIgnored var alertSound: @MainActor () -> Void = { NSSound.beep() }
    @ObservationIgnored var lastAlertSoundAt: Date = .distantPast
    static let alertSoundInterval: TimeInterval = 2
    @ObservationIgnored var loginItem: any LoginItemControlling = SystemLoginItem()
    @ObservationIgnored var appLocation: any AppLocating = SystemAppLocation()
    /// Setup was finished or skipped, or this install predates it.
    @ObservationIgnored var onboardingFinished = false
    /// The filter was active since setup was last shown for a removed or refused filter (`StoreKey.filterWasActive`).
    @ObservationIgnored var filterWasActive = false
    /// `backend.start()` has returned, so the backend can be activated.
    @ObservationIgnored var backendStarted = false
    /// Something asked to install the filter; `start()` does it if the backend was not started yet.
    @ObservationIgnored var filterActivationWanted = false
    @ObservationIgnored var filterActivationRequested = false
    @ObservationIgnored var licenseService: (any LicenseService)?
    @ObservationIgnored var licenseVault: (any LicenseVault)?
    @ObservationIgnored var monitorExpansionSeeded = false
    @ObservationIgnored var watchesNetwork = true
    @ObservationIgnored var networkWatcher: NetworkWatcher?
    /// Runs only while the user chose Location Services for the map (and `watchesNetwork` is on).
    @ObservationIgnored var homeLocator: HomeLocator?
    @ObservationIgnored var regionHomeLocation: GeoLocation?
    /// The last Location Services position, rounded to about a kilometre. Held in memory only, never stored.
    @ObservationIgnored var homeLocationFix: GeoPoint?
    /// Ends "Until Quit" rules when the app's last process exits, command-line tools included (set by `start()`).
    @ObservationIgnored var exitWatcher: ProcessExitWatcher?
    /// Clears `pause` when a timed pause runs out.
    @ObservationIgnored var pauseExpiry: Task<Void, Never>?
    /// Ends `networkDNSUntil` on time.
    @ObservationIgnored var networkDNSExpiry: Task<Void, Never>?
    /// The encrypted DNS configuration last sent to the backend; `.none` before the first push.
    @ObservationIgnored var pushedEncryptedDNS: EncryptedDNSConfiguration??
    /// The last send of an encrypted DNS configuration to the backend; the next one waits for it.
    @ObservationIgnored var encryptedDNSPush: Task<Void, Never>?
    @ObservationIgnored var networkReported = false
    @ObservationIgnored var blockedTodayStart: Int?
    @ObservationIgnored var clock: () -> Date = { Date() }
    /// When the Mac started (`kern.boottime`), which unlike `now - systemUptime` does not move while it sleeps.
    @ObservationIgnored var systemBoot: () -> Date = SystemBoot.time
    @ObservationIgnored var loginSession: () -> String? = LoginSession.id
    @ObservationIgnored public var interfaceCounters: (() -> InterfaceCounters.Snapshot?)?
    @ObservationIgnored var interfaceMeter = InterfaceRateMeter()
    @ObservationIgnored var accumulatedIn: Double = 0
    @ObservationIgnored var accumulatedOut: Double = 0
    @ObservationIgnored var accumulatedByApp: [String: Double] = [:]
    @ObservationIgnored var lastTick = Date()
    @ObservationIgnored var tickedDataVersion = -1
    @ObservationIgnored var tickedBucket = -1
    @ObservationIgnored var started = false
    @ObservationIgnored var commandSession: UUID?
    @ObservationIgnored var commandInProgress = false
    /// Set when the database could not be opened or read at launch. The rules here are then not the user's, so they are
    /// neither saved nor sent: the filter keeps the last configuration it was given.
    public internal(set) var databaseError: ModelError?
    @ObservationIgnored var persistenceUnavailable = false
    @ObservationIgnored var persistencePermanentlyUnavailable = false
    @ObservationIgnored var persistenceFailedOps = false
    @ObservationIgnored var persistenceRetryAttempt = 0
    @ObservationIgnored var restoreInProgress = false
    @ObservationIgnored var policyWriteRevision = 0
    @ObservationIgnored var persistenceQueue: ArraySlice<PersistOp> = []
    @ObservationIgnored var persistenceRetry: Task<Void, Never>?
    @ObservationIgnored var tasks: [Task<Void, Never>] = []
    @ObservationIgnored var persistenceWriter: Task<Void, Never>?
    @ObservationIgnored var applyPersist: @MainActor (PersistOp, Store) async throws -> Void = { try await $0.apply(to: $1) }
    @ObservationIgnored var persistenceRetryDelay: (Int) -> Duration = { attempt in
        .milliseconds(min(30_000, 500 * (1 << min(attempt, 6))))
    }
    @ObservationIgnored let log = Logger(subsystem: "io.egron.app", category: "model")

    // MARK: - Construction

    /// Without a backend the status is `.unavailable`; `start()` loads persisted state.
    public init(store: Store, backend: (any FilterBackend)? = nil, evaluator: (any RuleEvaluating)? = nil,
                geoIP: (any GeoIPResolving)? = nil, alertQueue: (any AlertQueueing)? = nil) {
        self.store = store
        self.backend = backend
        self.evaluator = evaluator
        self.geoIP = geoIP
        self.alertQueue = alertQueue
    }

    static let lastRouteKey = "lastRoute"

    /// Falls back to an in-memory store, reported through `lastError`, if the database cannot be opened.
    public static func live(databaseURL: URL = Store.defaultURL(), backend: (any FilterBackend)? = nil, evaluator: (any RuleEvaluating)? = nil,
                            geoIP: (any GeoIPResolving)? = nil, alertQueue: (any AlertQueueing)? = nil) -> AppModel {
        var openError: Error?
        let store: Store
        do { store = try Store(location: .file(databaseURL)) }
        catch {
            openError = error
            store = (try? Store(location: .memory)) ?? { fatalError("in-memory SQLite unavailable") }()
        }
        let model = AppModel(store: store, backend: backend, evaluator: evaluator, geoIP: geoIP, alertQueue: alertQueue)
        if let raw = UserDefaults.standard.string(forKey: lastRouteKey), let last = Route(rawValue: raw) { model.route = last }
        if let openError { model.databaseFailed(openError) }
        return model
    }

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
    public var activeProfile: Profile? { profiles.first { $0.id == activeProfileID } }

    public var statusText: String { status.localizedText }

    public var statusSubtitle: String {
        if lockdown { return status.isFiltering ? String(localized: "Lockdown") : String(localized: "Lockdown requested") }
        guard let profile = activeProfile else { return mode.localizedLongTitle }
        return [mode.localizedLongTitle, String(localized: "Profile “\(profile.name)”")].commaJoined
    }

    /// The menu bar header text, short enough for two lines so the panel never changes height.
    public var menuBarStatusText: String {
        if status == .active && !filterEnabled { return String(localized: "Protection is off") }
        if status.isFiltering, lockdown { return [status.localizedText, String(localized: "Lockdown")].commaJoined }
        if status.isFiltering, let pause { 
            return pause.until.map { String(localized: "Paused until \($0.formatted(date: .omitted, time: .shortened))") } ?? String(localized: "Paused until restart")
         }
        return status.isFiltering ? [status.localizedText, mode.localizedLongTitle].commaJoined : status.localizedText
    }

    public var connectionCount: Int { connectionsSince(Date().addingTimeInterval(-monitorRange.duration)).count }
    public var ruleCount: Int { rules.count }

    public var currentAlert: PendingAlert? {
        pendingAlerts.indices.contains(alertIndex) ? pendingAlerts[alertIndex] : nil
    }

    public var engineConfiguration: RuleEngine.Configuration {
        RuleEngine.Configuration(rules: rules, groups: groups.map(\.localCopy), blocklists: blocklists, appGroups: appGroups,
                                 profile: activeProfile, mode: mode, filterEnabled: filterEnabled,
                                 allowIncomingFromLocalNetwork: settings.allowIncomingFromLocalNetwork, pause: pause, lockdown: lockdown,
                                 denyWhenNoAppToAsk: settings.deniesWhenNoAppToAsk)
    }

    public func evaluate(_ flow: FlowDescriptor, now: Date = Date()) -> Verdict? {
        evaluator?.evaluate(flow, configuration: engineConfiguration, now: now)
    }
}

// MARK: - Persistence pipeline

enum PersistOp: Sendable {
    case rules([Rule]), deleteRules([UUID])
    case firewall(RuleGroup, [Rule], Blocklist?)
    case groups([RuleGroup]), deleteGroup(UUID)
    case appGroups([AppGroup]), deleteAppGroup(UUID)
    case profiles([Profile]), deleteProfile(UUID)
    case blocklist(Blocklist, withEntries: Bool), deleteBlocklist(UUID)
    case connections([Connection])
    case traffic([TrafficLedger.Row])
    case apps([AppIdentity])
    case setting(String, String)
    case appSettings(AppSettings)
    case snapshot(PolicySnapshot, String?, Date)
    case clearHistory
    case prune(now: Date, retentionDays: Int, cutoffs: [TrafficResolution: Int])
    case replaceRules(groups: [RuleGroup], rules: [Rule], appGroups: [AppGroup], profiles: [Profile], removingBlocklists: Set<UUID>,
                      previous: PolicySnapshot, at: Date)
    case barrier(CheckedContinuation<Void, Never>)

    func apply(to store: Store) async throws {
        switch self {
        case .rules(let r): try await store.save(rules: r)
        case .deleteRules(let ids): try await store.deleteRules(ids: ids)
        case .firewall(let g, let r, let b): try await store.saveFirewall(group: g, rules: r, blocklist: b)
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
        case .snapshot(let policy, let name, let now): try await store.saveSnapshot(policy, name: name, at: now)
        case .clearHistory: try await store.clearHistory()
        case .prune(let now, let days, let cutoffs): try await store.pruneHistory(now: now, connectionRetentionDays: days, ledgerCutoffs: cutoffs)
        case .replaceRules(let g, let r, let a, let profiles, let removed, let previous, let now):
            try await store.replaceRules(groups: g, rules: r, appGroups: a, profiles: profiles, removingBlocklists: removed,
                                         previous: previous, at: now)
        case .barrier(let c): c.resume()
        }
    }
}

extension AppModel {
    func persist(_ op: PersistOp) {
        guard databaseError == nil else {
            if case .barrier(let continuation) = op { continuation.resume() }
            return
        }
        // A queued write of an old row (even a counter update) must never land
        // after a restore and recreate a rule or list that the snapshot removed.
        switch op {
        case .rules, .deleteRules, .firewall, .groups, .deleteGroup, .appGroups, .deleteAppGroup,
             .profiles, .deleteProfile, .blocklist, .deleteBlocklist, .replaceRules,
             .setting(StoreKey.mode, _), .setting(StoreKey.activeProfileID, _):
            policyWriteRevision &+= 1
        default: break
        }
        persistenceQueue.append(op)
        // An explicit flush (including quit) gets one immediate attempt during backoff.
        if case .barrier = op {
            persistenceRetry?.cancel()
            persistenceRetry = nil
        }
        startPersistenceWriter()
    }

    private func startPersistenceWriter() {
        guard persistenceWriter == nil, persistenceRetry == nil else { return }
        persistenceWriter = Task { [weak self] in
            await self?.drainPersistence()
        }
    }

    private func drainPersistence() async {
        defer { persistenceWriter = nil }
        while let op = persistenceQueue.first {
            do {
                if case .barrier(let continuation) = op {
                    continuation.resume()
                } else {
                    try await applyPersist(op, store)
                }
            } catch {
                if let sqlite = error as? SQLiteError,
                   [SQLITE_FULL, SQLITE_BUSY, SQLITE_LOCKED, SQLITE_IOERR, SQLITE_CANTOPEN].contains(sqlite.code & 0xff) {
                    if !persistenceFailedOps { persistenceFailed(error) }
                    persistenceFailedOps = true
                    resumeQueuedBarriers()
                    let delay = persistenceRetryDelay(persistenceRetryAttempt)
                    persistenceRetryAttempt += 1
                    persistenceRetry = Task { [weak self] in
                        do { try await Task.sleep(for: delay) } catch { return }
                        guard !Task.isCancelled, let self else { return }
                        self.persistenceRetry = nil
                        self.startPersistenceWriter()
                    }
                    return
                }
                // A deterministic failure cannot be repaired by replaying the same payload.
                // Keep CLI writes disabled, but let independent saves proceed.
                persistencePermanentlyUnavailable = true
                persistenceFailed(error)
            }
            persistenceRetryAttempt = 0
            persistenceQueue.removeFirst()
            // ArraySlice pops in constant time but retains its backing storage.
            if persistenceQueue.startIndex >= persistenceQueue.count {
                persistenceQueue = ArraySlice(Array(persistenceQueue))
            }
        }
        persistenceFailedOps = false
        persistenceUnavailable = persistencePermanentlyUnavailable
    }

    private func resumeQueuedBarriers() {
        let barriers = persistenceQueue.compactMap { op -> CheckedContinuation<Void, Never>? in
            guard case .barrier(let continuation) = op else { return nil }
            return continuation
        }
        persistenceQueue.removeAll { op in
            if case .barrier = op { return true }
            return false
        }
        for barrier in barriers { barrier.resume() }
    }

    func databaseFailed(_ error: Error) {
        log.error("database unavailable: \(String(describing: error), privacy: .public)")
        databaseError = ModelError(title: String(localized: "Can’t open the Egron database"),
                                   message: String(localized: "Egron can’t read or change the active firewall configuration. \(error.localizedText)"))
        persistenceUnavailable = true
        persistencePermanentlyUnavailable = true
        lastError = databaseError
    }

    func persistenceFailed(_ error: Error) {
        persistenceUnavailable = true
        log.error("persistence failed: \(String(describing: error), privacy: .public)")
        lastError = ModelError(title: String(localized: "Couldn’t save changes"), message: error.localizedText)
    }

    public func flushPersistence() async {
        await settleVerdicts()
        flushDirtyState(force: true)
        await withCheckedContinuation { persist(.barrier($0)) }
    }

    func flushDirtyState(force: Bool = false) {
        // Dirty IDs and ledger keys already coalesce updates until the next successful drain.
        guard force || !persistenceFailedOps else { return }
        applyMatchCounts()
        if !dirtyFlowIDs.isEmpty {
            persist(.connections(dirtyFlowIDs.compactMap { flows[$0] }))
            dirtyFlowIDs.removeAll()
        }
        if !dirtyRuleIDs.isEmpty {
            let changed = dirtyRuleIDs.compactMap { id in ruleIndex(for: id).map { storedRules[$0] } }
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
