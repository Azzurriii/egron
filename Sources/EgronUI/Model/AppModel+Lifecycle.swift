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
        startLicenseChecks()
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
            // Nothing stored is open any more: whatever was live when the app last ran has ended since.
            flows = Dictionary(snapshot.connections.map { c in
                var c = c
                c.isLive = false
                if c.state == .established || c.state == .datagram { c.state = .closed }
                return (c.id, c)
            }, uniquingKeysWith: { first, _ in first })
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
    /// plays the system alert sound (once per burst). The floating panel shows the queue only while `settings.showAlerts` is on.
    func enqueueAlert(_ alert: PendingAlert) {
        guard let queue = alertQueue else { return }
        // Alerts are switched off: there is nobody to ask, so the connection is not left waiting.
        guard settings.showAlerts else { releaseUnasked([alert]); return }
        let before = queue.alerts.count
        queue.enqueue(alert)
        if queue.alerts.count > before {
            overflowNoticed = false   // there was room again
            let now = Date()
            if settings.playAlertSound, now.timeIntervalSince(lastAlertSoundAt) >= Self.alertSoundInterval {
                lastAlertSoundAt = now
                alertSound()
            }
        }
    }

    /// The alert queue is full and cannot ask about `alert`: its connection is denied once, and the user is told
    /// the first time (not for every connection while the queue stays full).
    public func alertQueueOverflowed(_ alert: PendingAlert) {
        if !overflowNoticed {
            overflowNoticed = true
            let waiting = pendingAlerts.count
            lastError = ModelError(title: "Too many alerts are waiting",
                                   message: "\(waiting) connections are waiting for an answer, so Egron is denying new ones without asking, starting with one from \(alert.app.name). Answer the waiting alerts, or switch to Silent Allow or Silent Deny.")
        }
        guard let backend else { return }
        Task { await backend.resolve(alert: alert, decision: AlertDecision(action: .deny, remember: .once, origin: .queueFull)) }
    }

    /// Lets held connections through once, without a rule, when no alert will be shown for them. This is what the
    /// filter does itself when Egron is not running to ask; holding them would only end in a timeout.
    func releaseUnasked(_ alerts: [PendingAlert]) {
        guard let backend, !alerts.isEmpty else { return }
        let decision = AlertDecision(action: .allow, remember: .once, origin: .alertsOff)
        Task { for a in alerts { await backend.resolve(alert: a, decision: decision) } }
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
            let listed = flows[c.id]?.lastSeen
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
            flowChanged(c.id, listedAt: listed)
        case .traffic(let id, let sent, let recv, let at):
            guard var c = flows[id] else { return }
            let listed = c.lastSeen
            c.bytesSent &+= sent; c.bytesReceived &+= recv; c.lastSeen = at; c.isLive = true
            flows[id] = c
            flowChanged(id, listedAt: listed)
        case .closed(let id, let at):
            guard var c = flows[id] else { return }
            let listed = c.lastSeen
            c.isLive = false; c.lastSeen = at
            if c.state == .established || c.state == .datagram { c.state = .closed }
            flows[id] = c
            flowChanged(id, listedAt: listed)
        case .appTerminated(let appID, _):
            appDidQuit(appID: appID)
        case .alertWithdrawn(let id):
            alertQueue?.withdraw(id: id)
        }
    }

    /// Records that a flow in `flows` was added or changed: it is written to the store by the next flush and placed
    /// in `connections` by the next `refreshConnections()`. `listedAt` is the `lastSeen` the flow had before the
    /// change (`nil` for a new flow), which is where the list still holds it.
    func flowChanged(_ id: String, listedAt previous: Date?) {
        dirtyFlowIDs.insert(id)
        flowChanges.note(id, listedAt: previous)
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

    /// Brings `connections` up to date with the flow table. Only the flows changed since the last call are moved:
    /// they are taken out of the sorted list and merged back in, so the cost follows what changed and how far down
    /// the list it was, not how much history is stored. Falls back to `rebuildConnections()` when most of the list
    /// changed or the list and the table disagree.
    func refreshConnections() {
        let changes = flowChanges
        flowChanges = FlowChanges()
        let changedCount = changes.listed.count + changes.added.count
        guard connections.count + changes.added.count == flows.count, changedCount * 2 <= flows.count else { return rebuildConnections() }
        guard changedCount > 0 else { return }
        guard let head = Self.mergedHead(of: connections, changes: changes, flows: flows) else { return rebuildConnections() }
        connections.replaceSubrange(0..<head.cut, with: head.rows)
        dataVersion &+= 1
    }

    /// The new start of `list` after `changes`: `rows` replaces `list[..<cut]`, and everything from `cut` on keeps
    /// its place (no changed flow was there and none belongs there now). `nil` when the list does not hold a
    /// changed flow where `changes` says it is.
    nonisolated static func mergedHead(of list: [Connection], changes: FlowChanges, flows: [String: Connection]) -> (cut: Int, rows: [Connection])? {
        // Where the changed flows sit now, and their new values in list order.
        var stale: [Int] = []
        stale.reserveCapacity(changes.listed.count)
        var changed: [Connection] = []
        changed.reserveCapacity(changes.listed.count + changes.added.count)
        for (id, listedAt) in changes.listed {
            let i = listIndex(lastSeen: listedAt, id: id, in: list)
            guard i < list.count, list[i].id == id, let now = flows[id] else { return nil }
            stale.append(i)
            changed.append(now)
        }
        for id in changes.added {
            guard let now = flows[id] else { return nil }
            changed.append(now)
        }
        stale.sort()
        changed.sort(by: listedBefore)
        guard let last = changed.last else { return (0, []) }

        let cut = max((stale.last ?? -1) + 1, listIndex(lastSeen: last.lastSeen, id: last.id, in: list))
        var rows: [Connection] = []
        rows.reserveCapacity(cut - stale.count + changed.count)
        var next = 0, skip = 0
        for i in 0..<cut {
            if skip < stale.count, stale[skip] == i { skip += 1; continue }
            let kept = list[i]
            while next < changed.count, listedBefore(changed[next], kept) { rows.append(changed[next]); next += 1 }
            rows.append(kept)
        }
        rows.append(contentsOf: changed[next...])
        return (cut, rows)
    }

    /// Rebuilds `connections` from the whole flow table (launch, and whenever the incremental path does not apply).
    func rebuildConnections() {
        flowChanges = FlowChanges()
        connections = flows.values.sorted(by: Self.listedBefore)
        dataVersion &+= 1
    }

    /// The order of `connections`: newest activity first, ties by id.
    nonisolated static func listedBefore(_ a: Connection, _ b: Connection) -> Bool {
        a.lastSeen != b.lastSeen ? a.lastSeen > b.lastSeen : a.id < b.id
    }

    /// Index in `list` (ordered by `listedBefore`) of the flow with this `lastSeen` and `id`, or where it would be
    /// inserted. Binary search.
    nonisolated static func listIndex(lastSeen: Date, id: String, in list: [Connection]) -> Int {
        var low = 0, high = list.count
        while low < high {
            let mid = (low + high) / 2
            let c = list[mid]
            if c.lastSeen != lastSeen ? c.lastSeen > lastSeen : c.id < id { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Runs once a second: rates, list refresh, periodic flush and housekeeping. Observable state is written only
    /// when its value changed, so a second in which nothing happened redraws nothing.
    func secondTick(_ n: Int) {
        let now = Date()
        let dt = max(0.25, now.timeIntervalSince(lastTick))
        lastTick = now
        let inRate = accumulatedIn / dt, outRate = accumulatedOut / dt
        let rates = accumulatedByApp.mapValues { $0 / dt }
        if liveInRate != inRate { liveInRate = inRate }
        if liveOutRate != outRate { liveOutRate = outRate }
        if appRates != rates { appRates = rates }
        accumulatedIn = 0; accumulatedOut = 0; accumulatedByApp.removeAll(keepingCapacity: true)
        if !flowChanges.isEmpty { refreshConnections() }
        // The traffic views read history up to "now": they need a new pass when data arrived, and when the newest
        // 10-second bucket rolled over (then the reports cached for the previous window are dropped too).
        let bucket = TrafficLedger.bucketStart(clock(), .tenSeconds)
        if bucket != tickedBucket { dataVersion &+= 1 }
        if dataVersion != tickedDataVersion {
            trafficRevision &+= 1
            tickedDataVersion = dataVersion; tickedBucket = bucket
        }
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
        // The list is ordered by last activity, so the flows past retention are its tail.
        let keep = now.addingTimeInterval(-Double(max(1, settings.historyRetentionDays)) * 86_400)
        refreshConnections()
        let kept = connectionsSince(keep).count
        guard kept < connections.count else { return }
        for c in connections[kept...] { flows[c.id] = nil; dirtyFlowIDs.remove(c.id) }
        connections.removeSubrange(kept...)
        dataVersion &+= 1
    }
}

/// The flows changed since `AppModel.connections` was last brought up to date.
nonisolated struct FlowChanges {
    /// Changed flows that are in the list, with the `lastSeen` they are listed under (their position in it).
    private(set) var listed: [String: Date] = [:]
    /// Flows that are not in the list yet.
    private(set) var added: Set<String> = []

    var isEmpty: Bool { listed.isEmpty && added.isEmpty }

    /// Notes a change. `previous` is the flow's `lastSeen` before the change, `nil` when the flow is new. Only the
    /// first change since the last refresh matters: that is the value the list still holds.
    mutating func note(_ id: String, listedAt previous: Date?) {
        guard listed[id] == nil, !added.contains(id) else { return }
        if let previous { listed[id] = previous } else { added.insert(id) }
    }
}
