import Foundation
import EgronCore

// MARK: - Loading, starting, events

extension AppModel {
    /// Loads persisted state, then starts the backend (if any) and begins consuming its streams.
    /// Idempotent; the app shell calls it at launch and `RootView` calls it again harmlessly.
    public func start() async {
        guard !started else { return }
        started = true
        if !isLoaded { await load() }
        syncLoginItem()
        scheduleVerdictReevaluation()
        if watchesNetwork {
            networkWatcher = NetworkWatcher(onChange: { [weak self] in self?.networkChanged($0) },
                                            onAccess: { [weak self] in self?.wifiNameAccess = $0 })
        }
        onSettingsChanged?(settings)
        tasks.append(Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                tick += 1
                self?.secondTick(tick)
            }
        })
        guard let backend else { status = .unavailable(reason: "Filter extension not installed"); return }
        tasks.append(Task { [weak self] in for await s in backend.statusStream { self?.status = s } })
        tasks.append(Task { [weak self] in for await e in backend.connectionEvents { self?.handle(e) } })
        tasks.append(Task { [weak self] in for await t in backend.trafficSamples { self?.handle(t) } })
        tasks.append(Task { [weak self] in for await a in backend.pendingAlerts { self?.enqueueAlert(a) } })
        await backend.start()
        await backend.setEnabled(filterEnabled)
        await backend.apply(configuration: engineConfiguration)
    }

    /// Stops consuming events and flushes pending writes. Call when the app terminates.
    public func stop() async {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        networkWatcher = nil
        await backend?.stop()
        await flushPersistence()
        started = false
    }

    func load() async {
        do {
            settings = try await store.loadAppSettings()
            let retention = Date().addingTimeInterval(-Double(max(1, settings.historyRetentionDays)) * 86_400)
            let snapshot = try await store.loadSnapshot(connectionsSince: retention)
            rules = snapshot.rules; groups = snapshot.groups; appGroups = snapshot.appGroups
            profiles = snapshot.profiles; blocklists = snapshot.blocklists
            flows = Dictionary(uniqueKeysWithValues: snapshot.connections.map { ($0.id, $0) })
            ledger = TrafficLedger()
            ledger.load(rows: snapshot.trafficRows)
            for app in try await store.loadApps() { ledger.registerApp(app) }
            for c in snapshot.connections { ledger.registerApp(c.app) }
            if let raw = try await store.setting(StoreKey.mode), let m = OperatingMode(rawValue: raw) { mode = m }
            if let raw = try await store.setting(StoreKey.activeProfileID), let id = UUID(uuidString: raw), profiles.contains(where: { $0.id == id }) { activeProfileID = id }
            filterEnabled = try await store.setting(StoreKey.filterEnabled) != "0"
            blockedTodayStart = try await store.setting(StoreKey.blockedTodayStart).flatMap(Int.init)
            bootstrapDefaults()
            resetDailyCounters(now: clock())
            refreshConnections()
            await purgeSessionRules()
        } catch {
            persistenceFailed(error)
            bootstrapDefaults()
        }
        isLoaded = true
    }

    /// First run: creates the one rule group ("My Rules", where new rules go) and one profile ("Default", the fallback)
    /// so rules can be created. These are real configuration, not sample data; nothing else is created.
    func bootstrapDefaults() {
        if groups.isEmpty {
            let g = RuleGroup(name: "My Rules", color: .blue, sortOrder: 0)
            groups = [g]
            persist(.groups([g]))
        }
        if profiles.isEmpty {
            let p = Profile(name: "Default", symbolName: "person.crop.circle", mode: .alert, isFallback: true,
                            enabledGroupIDs: Set(groups.map(\.id)), enabledBlocklistIDs: Set(blocklists.map(\.id)), sortOrder: 0)
            profiles = [p]
            persist(.profiles([p]))
        }
        enforceSingleFallback()
        if activeProfileID == nil || !profiles.contains(where: { $0.id == activeProfileID }) {
            activeProfileID = profiles.first?.id
            if let id = activeProfileID { persist(.setting(StoreKey.activeProfileID, id.uuidString)) }
        }
    }

    /// Exactly one profile is the fallback: stored data with none (or several) is repaired, keeping the first by order.
    func enforceSingleFallback() {
        guard !profiles.isEmpty, profiles.filter(\.isFallback).count != 1 else { return }
        let keep = (profiles.filter(\.isFallback).isEmpty ? profiles : profiles.filter(\.isFallback))
            .min { $0.sortOrder != $1.sortOrder ? $0.sortOrder < $1.sortOrder : $0.name < $1.name }?.id
        for i in profiles.indices where profiles[i].isFallback != (profiles[i].id == keep) {
            profiles[i].isFallback = profiles[i].id == keep
            persist(.profiles([profiles[i]]))
        }
    }

    /// "Blocked today" counts since local midnight: when the day has changed, the counters start again at zero.
    func resetDailyCounters(now: Date) {
        let start = Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970)
        guard blockedTodayStart != start else { return }
        blockedTodayStart = start
        for i in blocklists.indices where blocklists[i].blockedToday != 0 {
            blocklists[i].blockedToday = 0
            dirtyBlocklistIDs.insert(blocklists[i].id)
        }
        persist(.setting(StoreKey.blockedTodayStart, String(start)))
    }

    /// Queues a new alert and, when it is a new one (not folded into a queued alert) and the settings ask for it,
    /// plays the system alert sound. The floating panel shows the queue only while `settings.showAlerts` is on.
    func enqueueAlert(_ alert: PendingAlert) {
        guard let queue = alertQueue else { return }
        let before = queue.alerts.count
        queue.enqueue(alert)
        if queue.alerts.count > before, settings.showAlerts, settings.playAlertSound { alertSound() }
    }

    /// Removes rules that cannot be alive any more: expired dates, "until quit" rules from a previous run, and
    /// "until restart" rules after a reboot.
    func purgeSessionRules() async {
        let now = Date()
        let boot = Int(now.timeIntervalSince1970 - ProcessInfo.processInfo.systemUptime)
        let previousBoot = (try? await store.setting(StoreKey.bootTime)).flatMap { $0 }.flatMap(Int.init)
        let rebooted = previousBoot.map { abs($0 - boot) > 120 } ?? false
        persist(.setting(StoreKey.bootTime, String(boot)))
        let doomed = rules.filter { r in
            switch r.lifetime {
            case .forever: false
            case .untilQuit: true
            case .untilRestart: rebooted
            case .until(let d): d <= now
            }
        }
        guard !doomed.isEmpty else { return }
        let ids = Set(doomed.map(\.id))
        rules.removeAll { ids.contains($0.id) }
        persist(.deleteRules(Array(ids)))
    }

    // MARK: Events

    func handle(_ event: ConnectionEvent) {
        switch event {
        case .opened(var c):
            if c.endpoint.geo == nil { c.endpoint.geo = geoIP?.lookup(ip: c.endpoint.ip) }
            if var existing = flows[c.id] {
                existing.connectionCount += c.connectionCount
                existing.state = c.state; existing.verdict = c.verdict; existing.isLive = c.isLive
                existing.lastSeen = c.lastSeen; existing.establishedAt = c.establishedAt ?? existing.establishedAt; existing.pid = c.pid ?? existing.pid
                flows[c.id] = existing
            } else {
                flows[c.id] = c
            }
            ledger.record(app: c.app, at: c.lastSeen, connections: c.connectionCount, denied: c.isDenied ? c.connectionCount : 0)
            noteMatch(c.verdict, count: c.connectionCount, at: c.lastSeen)
            dirtyFlowIDs.insert(c.id); flowsNeedRefresh = true
        case .traffic(let id, let sent, let recv, let at):
            guard var c = flows[id] else { return }
            c.bytesSent &+= sent; c.bytesReceived &+= recv; c.lastSeen = at; c.isLive = true
            flows[id] = c
            dirtyFlowIDs.insert(id); flowsNeedRefresh = true
        case .closed(let id, let at):
            guard var c = flows[id] else { return }
            c.isLive = false; c.lastSeen = at
            if c.state == .established || c.state == .datagram { c.state = .closed }
            flows[id] = c
            dirtyFlowIDs.insert(id); flowsNeedRefresh = true
        case .appTerminated(let appID, _):
            appDidQuit(appID: appID)
        }
    }

    /// Application-level traffic: history buckets and live rates.
    func handle(_ t: TrafficSampleEvent) {
        ledger.record(app: t.app, at: t.at, bytesIn: t.bytesIn, bytesOut: t.bytesOut)
        accumulatedIn += Double(t.bytesIn); accumulatedOut += Double(t.bytesOut)
        accumulatedByApp[t.app.id, default: 0] += Double(t.bytesIn + t.bytesOut)
    }

    private func noteMatch(_ verdict: Verdict, count: Int, at date: Date) {
        if let id = verdict.matchedRuleID, let i = rules.firstIndex(where: { $0.id == id }) {
            rules[i].matchCount += count; rules[i].lastMatchedAt = date
            dirtyRuleIDs.insert(id)
        } else if let id = verdict.matchedBlocklistID, let i = blocklists.firstIndex(where: { $0.id == id }) {
            blocklists[i].blockedToday += count
            dirtyBlocklistIDs.insert(id)
        }
    }

    /// Rebuilds `connections` from the flow table.
    func refreshConnections() {
        connections = flows.values.sorted { $0.lastSeen != $1.lastSeen ? $0.lastSeen > $1.lastSeen : $0.id < $1.id }
        flowsNeedRefresh = false
        dataVersion &+= 1
    }

    /// Runs once a second: rates, list refresh, periodic flush and housekeeping.
    func secondTick(_ n: Int) {
        let now = Date()
        let dt = max(0.25, now.timeIntervalSince(lastTick))
        lastTick = now
        liveInRate = accumulatedIn / dt
        liveOutRate = accumulatedOut / dt
        appRates = accumulatedByApp.mapValues { $0 / dt }
        accumulatedIn = 0; accumulatedOut = 0; accumulatedByApp.removeAll(keepingCapacity: true)
        if flowsNeedRefresh { refreshConnections() }
        dataVersion &+= 1
        trafficRevision &+= 1
        resetDailyCounters(now: clock())
        if n % 5 == 0 { flushDirtyState() }
        if n % 60 == 0 { housekeeping(now) }
    }

    func housekeeping(_ now: Date) {
        let expired = rules.filter { $0.lifetime.isExpired(at: now) }
        if !expired.isEmpty {
            let ids = Set(expired.map(\.id))
            rules.removeAll { ids.contains($0.id) }
            persist(.deleteRules(Array(ids)))
            pushConfiguration()
        }
        let cutoffs = ledger.prune(now: now)
        persist(.prune(now: now, retentionDays: settings.historyRetentionDays, cutoffs: cutoffs))
        let keep = now.addingTimeInterval(-Double(max(1, settings.historyRetentionDays)) * 86_400)
        if flows.values.contains(where: { $0.lastSeen < keep }) {
            flows = flows.filter { $0.value.lastSeen >= keep }
            refreshConnections()
        }
    }
}
