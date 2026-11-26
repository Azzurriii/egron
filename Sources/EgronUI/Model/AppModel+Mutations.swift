import Foundation
import AppKit
import EgronCore

// MARK: - Mutations (update state immediately, persist + push to the backend asynchronously)

extension AppModel {
    // MARK: Plumbing

    /// Sends the current configuration to the backend. Called automatically after every change below.
    public func pushConfiguration() {
        let config = engineConfiguration
        scheduleVerdictReevaluation()
        guard let backend else { return }
        Task { await backend.apply(configuration: config) }
    }

    private func fail(_ title: String, _ message: String) { lastError = ModelError(title: title, message: message) }

    // MARK: Mode, filter, profile

    /// Sets how unknown connections are handled (menu bar, profile screen).
    public func setMode(_ newMode: OperatingMode) {
        mode = newMode
        persist(.setting(StoreKey.mode, newMode.rawValue))
        pushConfiguration()
    }

    /// Turns the filter on or off. `status` reflects what the backend actually did.
    public func setFilterEnabled(_ enabled: Bool) {
        filterEnabled = enabled
        persist(.setting(StoreKey.filterEnabled, enabled ? "1" : "0"))
        let config = engineConfiguration
        scheduleVerdictReevaluation()
        guard let backend else { return }
        Task { await backend.setEnabled(enabled); await backend.apply(configuration: config) }
    }

    /// Makes a profile active and adopts its operating mode.
    public func switchProfile(_ id: UUID) {
        guard let p = profiles.first(where: { $0.id == id }) else { return }
        activeProfileID = id
        mode = p.mode
        persist(.setting(StoreKey.activeProfileID, id.uuidString))
        persist(.setting(StoreKey.mode, p.mode.rawValue))
        pushConfiguration()
    }

    /// Reports a network change. With automatic switching on, activates the matching profile (or the fallback).
    /// The first report (at launch) only activates a profile that names the network, so the profile the user chose
    /// is not replaced by the fallback at every launch; later changes fall back when no profile matches.
    /// A report equal to the previous one changes nothing.
    public func networkChanged(_ context: NetworkContext) {
        let isFirst = !networkReported
        let isChange = context != network
        networkReported = true
        network = context
        guard settings.switchProfilesAutomatically, isFirst || isChange else { return }
        let target = isFirst ? profiles.sorted { $0.sortOrder < $1.sortOrder }.first { $0.matches(context) }
                             : ProfileSwitcher.select(from: profiles, for: context)
        guard let p = target, p.id != activeProfileID else { return }
        switchProfile(p.id)
    }

    // MARK: Rules

    /// Validation problems for a rule ("“x y” is not a valid host name"). Empty = valid.
    public func validate(_ rule: Rule) -> [String] { RuleValidator.validate(rule) }

    /// Adds a rule at the end of its group. Returns the stored rule, or `nil` (and sets `lastError`) if invalid.
    @discardableResult
    public func addRule(_ rule: Rule) -> Rule? {
        if let issue = validate(rule).first { fail("Can’t create the rule", issue); return nil }
        var r = rule
        r.sortOrder = (rules.filter { $0.groupID == r.groupID }.map(\.sortOrder).max() ?? -1) + 1
        rules.append(r)
        persist(.rules([r]))
        pushConfiguration()
        return r
    }

    /// Replaces a rule by id.
    public func updateRule(_ rule: Rule) {
        guard let i = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        if let issue = validate(rule).first { fail("Can’t save the rule", issue); return }
        rules[i] = rule
        persist(.rules([rule]))
        pushConfiguration()
    }

    /// Deletes a rule. Returns false when no such rule exists.
    @discardableResult
    public func deleteRule(_ id: UUID) -> Bool {
        guard rule(id: id) != nil else { return false }
        rules.removeAll { $0.id == id }
        if selectedRuleID == id { selectedRuleID = nil }
        persist(.deleteRules([id]))
        pushConfiguration()
        return true
    }

    /// Inserts a copy ("… copy" in the notes is not added; the copy has a fresh id, zero matches, now as creation date).
    @discardableResult
    public func duplicateRule(_ id: UUID) -> Rule? {
        guard var r = rule(id: id) else { return nil }
        r.id = UUID(); r.matchCount = 0; r.lastMatchedAt = nil; r.createdAt = Date()
        if !r.name.isEmpty { r.name += " copy" }
        return addRule(r)
    }

    /// Turns a rule on or off.
    public func toggleRule(_ id: UUID) {
        guard let i = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[i].isEnabled.toggle()
        persist(.rules([rules[i]]))
        pushConfiguration()
    }

    public func setRuleEnabled(_ id: UUID, _ enabled: Bool) {
        guard let i = rules.firstIndex(where: { $0.id == id }), rules[i].isEnabled != enabled else { return }
        toggleRule(id)
    }

    /// Changes allow/deny of a rule (the segmented control in the inspector).
    public func setRuleAction(_ id: UUID, _ action: RuleAction) {
        guard var r = rule(id: id) else { return }
        r.action = action
        updateRule(r)
    }

    /// Reorders rules inside a group for `List.onMove`. Order is display-only; precedence never depends on it.
    public func moveRules(in group: RuleGroup, fromOffsets: IndexSet, toOffset: Int) {
        var ordered = rules(in: group)
        ordered.move(fromOffsets: fromOffsets, toOffset: toOffset)
        for (i, r) in ordered.enumerated() { if let idx = rules.firstIndex(where: { $0.id == r.id }) { rules[idx].sortOrder = i } }
        persist(.rules(ordered.compactMap { rule(id: $0.id) }))
    }

    /// Moves a rule to another group (appended at the end).
    public func moveRule(_ id: UUID, toGroup groupID: UUID) {
        guard var r = rule(id: id), group(id: groupID) != nil, r.groupID != groupID else { return }
        r.groupID = groupID
        r.sortOrder = (rules.filter { $0.groupID == groupID }.map(\.sortOrder).max() ?? -1) + 1
        updateRule(r)
    }

    /// Quick Allow/Deny for one server (Network Monitor inspector). Updates the rule this screen created for the same
    /// app + host + port, or creates one in "My Rules". The stored flows' verdicts follow the new rule (that flow at
    /// once, the others in the coalesced re-evaluation).
    @discardableResult
    public func setDecision(_ action: RuleAction, for c: Connection) -> Rule? {
        let ref = c.app.ref()
        let server: ServerMatcher = c.endpoint.host.map { .host($0) } ?? CIDR(c.endpoint.ip).map { .cidr($0) } ?? .any
        let cond = RuleCondition(app: .app(ref), server: server, port: .single(c.endpoint.port), transport: .any,
                                 direction: c.direction == .incoming ? .incoming : .outgoing)
        let stored: Rule
        if var existing = rules.first(where: { $0.condition == cond && $0.lifetime == .forever }) {
            existing.action = action
            updateRule(existing)
            stored = existing
        } else {
            guard let g = defaultGroup else { fail("No rule group", "Create a rule group first."); return nil }
            guard let added = addRule(Rule(action: action, condition: cond, groupID: g.id)) else { return nil }
            stored = added
        }
        reevaluateVerdictNow(ofFlow: c.id)
        return stored
    }

    // MARK: Rule groups

    @discardableResult
    public func addGroup(name: String, color: GroupColor = .blue) -> RuleGroup {
        let g = RuleGroup(name: name, color: color, sortOrder: (groups.map(\.sortOrder).max() ?? -1) + 1)
        groups.append(g)
        persist(.groups([g]))
        // New groups are enabled in the active profile so their rules take effect.
        if var p = activeProfile { p.enabledGroupIDs.insert(g.id); updateProfile(p) }
        return g
    }

    public func updateGroup(_ group: RuleGroup) {
        guard let i = groups.firstIndex(where: { $0.id == group.id }) else { return }
        groups[i] = group
        persist(.groups([group]))
        pushConfiguration()
    }

    /// Deletes a group and its rules. Returns false when no such group exists.
    @discardableResult
    public func deleteGroup(_ id: UUID) -> Bool {
        guard group(id: id) != nil else { return false }
        let doomed = rules.filter { $0.groupID == id }.map(\.id)
        rules.removeAll { $0.groupID == id }
        groups.removeAll { $0.id == id }
        for i in profiles.indices where profiles[i].enabledGroupIDs.remove(id) != nil { persist(.profiles([profiles[i]])) }
        persist(.deleteRules(doomed)); persist(.deleteGroup(id))
        pushConfiguration()
        return true
    }

    /// Enables or disables a group everywhere.
    public func setGroupEnabled(_ id: UUID, _ enabled: Bool) {
        guard var g = group(id: id) else { return }
        g.isEnabled = enabled
        updateGroup(g)
    }

    // MARK: Application groups

    @discardableResult
    public func addAppGroup(name: String, members: [AppRef] = []) -> AppGroup {
        let g = AppGroup(name: name, members: members)
        appGroups.append(g)
        persist(.appGroups([g]))
        pushConfiguration()
        return g
    }

    public func updateAppGroup(_ group: AppGroup) {
        guard let i = appGroups.firstIndex(where: { $0.id == group.id }) else { return }
        appGroups[i] = group
        persist(.appGroups([group]))
        pushConfiguration()
    }

    /// Deletes an application group. Rules that target the group cannot match anything afterwards, so they are
    /// deleted with it when `deletingRules` is true; when it is false and any rule targets the group nothing is
    /// deleted and the result is false (ask the user, then call again with `true`). Returns true when deleted.
    @discardableResult
    public func deleteAppGroup(_ id: UUID, deletingRules: Bool) -> Bool {
        guard let group = appGroups.first(where: { $0.id == id }) else { return false }
        let targeting = rules(targeting: group)
        if !targeting.isEmpty {
            guard deletingRules else { return false }
            let ids = Set(targeting.map(\.id))
            rules.removeAll { ids.contains($0.id) }
            if let selected = selectedRuleID, ids.contains(selected) { selectedRuleID = nil }
            persist(.deleteRules(Array(ids)))
        }
        appGroups.removeAll { $0.id == id }
        persist(.deleteAppGroup(id))
        pushConfiguration()
        return true
    }

    /// "Allow all" / "Deny all" for one application: creates the app-wide rule (any server, any port) in the default
    /// group, or updates and turns on the existing one (`appWideRule(for:action:)`). More specific rules still win.
    @discardableResult
    public func setAppWideDecision(_ action: RuleAction, for app: AppIdentity) -> Rule? {
        if var existing = appWideRule(for: app, action: action) {
            existing.action = action
            existing.isEnabled = true
            updateRule(existing)
            return existing
        }
        guard let g = defaultGroup else { fail("No rule group", "Create a rule group first."); return nil }
        return addRule(Rule(action: action, condition: appWideCondition(for: app, action: action), groupID: g.id))
    }

    // MARK: Profiles

    @discardableResult
    public func addProfile(name: String) -> Profile {
        let p = Profile(name: name, autoSwitch: false, enabledGroupIDs: Set(groups.filter(\.isEnabled).map(\.id)),
                        enabledBlocklistIDs: Set(blocklists.filter(\.isEnabled).map(\.id)), sortOrder: (profiles.map(\.sortOrder).max() ?? -1) + 1)
        profiles.append(p)
        persist(.profiles([p]))
        return p
    }

    /// Saves a profile. Exactly one profile is the fallback: marking this one makes it the fallback and clears the
    /// flag on the others; clearing the flag on the current fallback is ignored (choose another profile instead).
    /// Editing the active profile's mode also sets the operating mode.
    public func updateProfile(_ profile: Profile) {
        guard let i = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        var p = profile
        if profiles[i].isFallback { p.isFallback = true }
        let modeEdited = profiles[i].mode != p.mode
        profiles[i] = p
        persist(.profiles([p]))
        if p.isFallback {
            for j in profiles.indices where j != i && profiles[j].isFallback {
                profiles[j].isFallback = false
                persist(.profiles([profiles[j]]))
            }
        }
        if p.id == activeProfileID {
            // Only an edit of the profile's mode changes the operating mode (the menu bar may have set another one).
            if modeEdited { mode = p.mode; persist(.setting(StoreKey.mode, p.mode.rawValue)) }
            pushConfiguration()
        }
    }

    /// Why a profile cannot be deleted right now, or `nil` when it can (see `deleteProfile`).
    public func deletionBlocker(for profile: Profile) -> String? {
        if profiles.count <= 1 { return "The last profile can’t be deleted." }
        if profile.id == activeProfileID { return "“\(profile.name)” is active. Activate another profile before deleting it." }
        if profile.isFallback { return "“\(profile.name)” is the fallback profile. Make another profile the fallback before deleting it." }
        return nil
    }

    @discardableResult
    public func duplicateProfile(_ id: UUID) -> Profile? {
        guard var p = profiles.first(where: { $0.id == id }) else { return nil }
        p.id = UUID(); p.name += " copy"; p.isFallback = false; p.autoSwitch = false
        p.sortOrder = (profiles.map(\.sortOrder).max() ?? -1) + 1
        profiles.append(p)
        persist(.profiles([p]))
        return p
    }

    /// Deletes a profile. The last profile, the active profile and the fallback profile cannot be deleted
    /// (returns false; `deletionBlocker(for:)` says why).
    @discardableResult
    public func deleteProfile(_ id: UUID) -> Bool {
        guard let profile = profiles.first(where: { $0.id == id }), deletionBlocker(for: profile) == nil else { return false }
        profiles.removeAll { $0.id == id }
        persist(.deleteProfile(id))
        return true
    }

    /// Enables a rule group for one profile.
    public func setGroup(_ groupID: UUID, enabled: Bool, in profileID: UUID) {
        guard var p = profiles.first(where: { $0.id == profileID }) else { return }
        if enabled { p.enabledGroupIDs.insert(groupID) } else { p.enabledGroupIDs.remove(groupID) }
        updateProfile(p)
    }

    /// Enables a blocklist for one profile.
    public func setBlocklist(_ listID: UUID, enabled: Bool, in profileID: UUID) {
        guard var p = profiles.first(where: { $0.id == profileID }) else { return }
        if enabled { p.enabledBlocklistIDs.insert(listID) } else { p.enabledBlocklistIDs.remove(listID) }
        updateProfile(p)
    }

    /// Adds the current Wi-Fi network to a profile's automatic-switching list (no-op without an SSID).
    public func addCurrentNetwork(to profileID: UUID) {
        guard let ssid = network.ssid, var p = profiles.first(where: { $0.id == profileID }), !p.wifiNetworks.contains(ssid) else { return }
        p.wifiNetworks.append(ssid)
        updateProfile(p)
    }

    // MARK: Blocklists

    /// Turns a blocklist on or off globally.
    public func toggleBlocklist(_ id: UUID) {
        guard let i = blocklists.firstIndex(where: { $0.id == id }) else { return }
        blocklists[i].isEnabled.toggle()
        persist(.blocklist(blocklists[i], withEntries: false))
        pushConfiguration()
    }

    /// Imports a local text file as a blocklist. The file is read as data only (no network, no execution).
    /// Importing a file that is already a list re-reads it: that list's entries are replaced and no second list is
    /// created. Throws if the file cannot be read, is too large, or contains no valid entries.
    @discardableResult
    public func importBlocklist(url: URL) async throws -> Blocklist {
        let name = url.lastPathComponent
        let path = Self.normalizedPath(url.path)
        let parsed = try await Task.detached(priority: .userInitiated) { () throws -> BlocklistParser.Result in
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            if let size = values.fileSize, size > BlocklistParser.maxBytes { throw CocoaError(.fileReadTooLarge) }
            let data = try Data(contentsOf: url)
            return BlocklistParser.parse(String(decoding: data, as: UTF8.self))
        }.value
        guard !parsed.entries.isEmpty else {
            throw NSError(domain: "io.egron", code: 1, userInfo: [NSLocalizedDescriptionKey: "“\(name)” has no valid domains, addresses or ranges."])
        }
        // Looked up after the await, so two overlapping imports of one file cannot both create a list.
        if let i = blocklists.firstIndex(where: { Self.normalizedPath($0.location) == path }) {
            blocklists[i].entries = parsed.entries
            blocklists[i].updatedAt = Date()
            persist(.blocklist(blocklists[i], withEntries: true))
            pushConfiguration()
            return blocklists[i]
        }
        let list = Blocklist(name: name, summary: "A plain-text list you imported. Egron reads it as data only: one domain, address or range per line. Import the file again to refresh the list.",
                             source: .imported(path: path), entries: parsed.entries, updatedAt: Date(),
                             sortOrder: (blocklists.map(\.sortOrder).max() ?? -1) + 1)
        blocklists.append(list)
        if var p = activeProfile { p.enabledBlocklistIDs.insert(list.id); updateProfile(p) }
        persist(.blocklist(list, withEntries: true))
        pushConfiguration()
        return list
    }

    private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Writes a list's entries, one per line, to `url`.
    public func exportBlocklist(_ id: UUID, to url: URL) throws {
        guard let list = blocklists.first(where: { $0.id == id }) else {
            throw NSError(domain: "io.egron", code: 2, userInfo: [NSLocalizedDescriptionKey: "The list no longer exists."])
        }
        try (list.entries.map(\.value).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Removes a blocklist (and its entries).
    public func removeBlocklist(_ id: UUID) {
        blocklists.removeAll { $0.id == id }
        for i in profiles.indices where profiles[i].enabledBlocklistIDs.remove(id) != nil { persist(.profiles([profiles[i]])) }
        if selectedBlocklistID == id { selectedBlocklistID = nil }
        persist(.deleteBlocklist(id))
        pushConfiguration()
    }

    // MARK: Alerts

    /// Answers the alert: creates the rule the decision implies (unless "Once"), tells the backend, and removes the
    /// alert (and any identical attempts folded into it) from the queue.
    public func resolveAlert(_ alert: PendingAlert, decision: AlertDecision) async {
        let answered = alertQueue?.resolve(alert) ?? [alert]
        if let g = defaultGroup, let rule = decision.makeRule(for: alert, groupID: g.id) { addRule(rule) }
        guard let backend else { return }
        for a in answered { await backend.resolve(alert: a, decision: decision) }
    }

    /// "Allow All" / "Deny All": answers every queued alert with the same choice. Each alert gets the rule `decision`
    /// implies for its own app, server and port; alerts that imply the same rule share one, and an identical rule
    /// that already exists is not added again. The rules are saved and pushed to the backend in one step.
    public func resolveAllAlerts(decision: AlertDecision) async {
        let queued = pendingAlerts
        guard !queued.isEmpty else { return }
        var answered: [PendingAlert] = []
        var made: [Rule] = []
        for alert in queued {
            answered += alertQueue?.resolve(alert) ?? [alert]
            guard let g = defaultGroup, let rule = decision.makeRule(for: alert, groupID: g.id) else { continue }
            let same: (Rule) -> Bool = { $0.action == rule.action && $0.condition == rule.condition && $0.lifetime == rule.lifetime }
            guard !made.contains(where: same), !rules.contains(where: same), validate(rule).isEmpty else { continue }
            made.append(rule)
        }
        if !made.isEmpty {
            var next = rules.filter { $0.groupID == made[0].groupID }.map(\.sortOrder).max() ?? -1
            for i in made.indices { next += 1; made[i].sortOrder = next }
            rules.append(contentsOf: made)
            persist(.rules(made))
            pushConfiguration()
        }
        guard let backend else { return }
        for a in answered { await backend.resolve(alert: a, decision: decision) }
    }

    /// "Allow" / "Deny" with the default scope from settings (domain, this port, remembered as configured, never "once").
    public func quickResolve(_ alert: PendingAlert, _ action: RuleAction) async {
        var d = AlertDecision(action: action, serverScope: settings.defaultAlertScope, portScope: .one, remember: settings.defaultAlertRemember)
        if d.remember == .once { d.remember = .forever }
        await resolveAlert(alert, decision: d)
    }

    /// Answers the alert whose "More Options…" editor just saved a rule: the rule already exists, so only the
    /// queue and the backend are told (never a second rule). Skipped when the alert is gone, or when the rule
    /// asks again (`.ask` decides nothing).
    func answerAlert(_ alert: PendingAlert, savedRuleAction action: RuleAction) {
        guard action != .ask, pendingAlerts.contains(where: { $0.id == alert.id }) else { return }
        let answered = alertQueue?.resolve(alert) ?? []
        guard let backend else { return }
        let decision = AlertDecision(action: action)
        Task { for a in answered { await backend.resolve(alert: a, decision: decision) } }
    }

    public func showNextAlert() { alertQueue?.showNext() }
    public func showPreviousAlert() { alertQueue?.showPrevious() }

    // MARK: Rule editor

    /// Presents the editor for a new rule. With a connection the draft is prefilled (that app, its domain, its port).
    public func presentNewRuleEditor(for connection: Connection? = nil) {
        guard let g = defaultGroup else { fail("No rule group", "Create a rule group first."); return }
        var rule = Rule(action: .allow, condition: RuleCondition(), groupID: g.id)
        var context: String?
        if let c = connection {
            rule.condition = RuleCondition(app: .app(c.app.ref()),
                                           server: c.endpoint.host.map { .domain(DomainName.baseDomain(of: $0)) } ?? CIDR(c.endpoint.ip).map { .cidr($0) } ?? .any,
                                           port: .single(c.endpoint.port), direction: c.direction == .incoming ? .incoming : .outgoing)
            context = "From the connection to \(c.endpoint.displayHost)"
        }
        ruleEditorRequest = RuleEditorRequest(rule: rule, isNew: true, context: context)
        windowOpener?()
    }

    /// Presents the editor prefilled from an alert ("More Options…").
    /// Committing the rule answers the alert (and the duplicates folded into it) with the rule's action; dismissing
    /// the editor leaves it pending.
    public func presentNewRuleEditor(for alert: PendingAlert, decision: AlertDecision? = nil) {
        guard let g = defaultGroup else { fail("No rule group", "Create a rule group first."); return }
        let d = decision ?? AlertDecision(action: .allow, serverScope: settings.defaultAlertScope, portScope: .one, remember: .forever)
        let rule = d.makeRule(for: alert, groupID: g.id)
            ?? Rule(action: d.action, condition: RuleCondition(app: .app(alert.app.ref()), server: .host(alert.endpoint.displayHost), port: .single(alert.endpoint.port)), groupID: g.id)
        ruleEditorRequest = RuleEditorRequest(rule: rule, isNew: true, context: "From the connection to \(alert.endpoint.displayHost)", alert: alert)
        windowOpener?()
    }

    /// Presents the editor for a new rule for one application (any server, outgoing), e.g. from the Applications screen.
    public func presentNewRuleEditor(forApp app: AppIdentity) {
        guard let g = defaultGroup else { fail("No rule group", "Create a rule group first."); return }
        let rule = Rule(action: .allow, condition: RuleCondition(app: .app(app.ref()), direction: .outgoing), groupID: g.id)
        ruleEditorRequest = RuleEditorRequest(rule: rule, isNew: true, context: "For \(app.name)")
        windowOpener?()
    }

    public func presentRuleEditor(editing rule: Rule) {
        ruleEditorRequest = RuleEditorRequest(rule: rule, isNew: false, context: nil)
    }

    /// Saves the sheet's rule (add or update) and dismisses it. Returns false (sheet stays) if validation failed.
    @discardableResult
    public func commitRuleEditor(_ request: RuleEditorRequest) -> Bool {
        if !validate(request.rule).isEmpty { return false }
        if request.isNew { guard addRule(request.rule) != nil else { return false } } else { updateRule(request.rule) }
        selectedRuleID = request.rule.id
        ruleEditorRequest = nil
        if let alert = request.alert { answerAlert(alert, savedRuleAction: request.rule.action) }
        return true
    }

    public func dismissRuleEditor() { ruleEditorRequest = nil }

    // MARK: Navigation

    /// The user picked a section (sidebar, Settings button): shows it and clears the search field.
    public func select(_ route: Route) {
        if self.route != route { searchText = "" }
        self.route = route
        rememberRoute()
    }

    /// Remembers the section on screen so the next launch reopens it.
    func rememberRoute() { UserDefaults.standard.set(route.rawValue, forKey: AppModel.lastRouteKey) }

    /// Shows a section and opens the main window if it is closed. Without `search` this is plain navigation (the
    /// search field is cleared when the section changes); with `search` the field is set to that term. Going to the
    /// Network Monitor with a term also resets its filters, so the rows asked for are not hidden by an old filter.
    public func navigate(to route: Route, search: String = "") {
        if self.route != route || !search.isEmpty { searchText = search }
        if route == .networkMonitor && !search.isEmpty { monitorFilter = MonitorFilter() }
        self.route = route
        rememberRoute()
        windowOpener?()
    }

    /// "Show in Network Monitor" / "Show Related": the monitor filtered by the connection's host.
    public func showInMonitor(_ c: Connection) {
        selectedConnectionID = c.id
        navigate(to: .networkMonitor, search: c.endpoint.displayHost)
    }

    /// "Show all" under Recently Denied: the Network Monitor with only denied connections, no search term.
    public func showDeniedInMonitor() {
        monitorFilter = MonitorFilter()
        monitorFilter.decision = .denied
        // Show a range that actually contains denied connections.
        if !connectionsInRange(monitorRange).contains(where: \.isDenied), let denied = connections.first(where: \.isDenied),
           let wider = TrafficRange.monitorRanges.first(where: { $0.duration >= Date().timeIntervalSince(denied.lastSeen) }) {
            monitorRange = wider
        }
        navigate(to: .networkMonitor)
        searchText = ""
    }

    /// Called when an application quits (from the backend or an observer): removes its "Until Quit" rules.
    public func appDidQuit(appID: String) {
        let doomed = rules.filter { r in
            guard r.lifetime == .untilQuit, case .app(let ref) = r.condition.app else { return false }
            return ref.bundleID == appID || ref.path == appID
        }
        guard !doomed.isEmpty else { return }
        let ids = Set(doomed.map(\.id))
        rules.removeAll { ids.contains($0.id) }
        persist(.deleteRules(Array(ids)))
        pushConfiguration()
    }

    // MARK: Settings, history, import/export

    public func updateSettings(_ change: (inout AppSettings) -> Void) {
        var updated = settings
        change(&updated)
        // The stored preference always mirrors what the system really did.
        if updated.launchAtLogin != settings.launchAtLogin { updated.launchAtLogin = applyLoginItem(updated.launchAtLogin) }
        guard updated != settings else { return }   // no-op writes must not invalidate observers (scene bindings call this)
        if updated.showLocations != settings.showLocations {
            dataVersion &+= 1
            if !updated.showLocations && monitorGrouping == .countries { monitorGrouping = .apps }
        }
        let alertsSwitchedOff = settings.showAlerts && !updated.showAlerts
        settings = updated
        if alertsSwitchedOff, let queue = alertQueue {
            releaseUnasked(queue.alerts.flatMap { queue.resolve($0) })
        }
        persist(.appSettings(settings))
        onSettingsChanged?(settings)
    }

    /// Registers or removes Egron as a login item and returns whether it is now on. A failure is reported through
    /// `lastError` and leaves the setting at what the system reports.
    private func applyLoginItem(_ on: Bool) -> Bool {
        do { try loginItem.setEnabled(on) }
        catch {
            fail(on ? "Couldn’t open Egron at login" : "Couldn’t remove Egron from login items", error.localizedDescription)
        }
        loginItemStatus = loginItem.status
        return loginItemStatus.isOn
    }

    /// Re-reads the system's login-item state into `loginItemStatus` and `settings.launchAtLogin`, so the two cannot
    /// diverge (the user can remove the item in System Settings at any time). Call when the Settings screen appears.
    public func syncLoginItem() {
        loginItemStatus = loginItem.status
        guard settings.launchAtLogin != loginItemStatus.isOn else { return }
        settings.launchAtLogin = loginItemStatus.isOn
        persist(.appSettings(settings))
    }

    /// The folder where a city-level `.mmdb` database is picked up at launch
    /// (`~/Library/Application Support/Egron/GeoIP`).
    public var geoIPFolderURL: URL {
        Store.defaultURL().deletingLastPathComponent().appendingPathComponent("GeoIP", isDirectory: true)
    }

    /// Shows the GeoIP folder in Finder, creating it first when it does not exist yet.
    public func revealGeoIPFolder() {
        let folder = geoIPFolderURL
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        } catch {
            fail("Couldn’t open the GeoIP folder", error.localizedDescription)
        }
    }

    /// Asks macOS for the Location access that Wi-Fi names need (the system prompt appears once). Egron reads only
    /// the network name, never the location. Only call this from a button the user pressed.
    public func requestWiFiNameAccess() { networkWatcher?.requestAccess() }

    /// Opens System Settings > Privacy & Security > Location Services, where the access can be granted after it was denied.
    public func openLocationPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") { NSWorkspace.shared.open(url) }
    }

    /// Opens System Settings > General > Login Items (when the system wants the user to approve Egron).
    public func openLoginItemSettings() { loginItem.openSystemSettings() }

    /// Deletes connection history and traffic aggregates. Rules, profiles and blocklists are kept.
    public func clearHistory() {
        flows.removeAll(); dirtyFlowIDs.removeAll(); flowChanges = FlowChanges(); connections = []
        ledger.removeAll()
        for i in blocklists.indices { blocklists[i].blockedToday = 0; dirtyBlocklistIDs.insert(blocklists[i].id) }
        for i in rules.indices { rules[i].matchCount = 0; rules[i].lastMatchedAt = nil; dirtyRuleIDs.insert(rules[i].id) }
        selectedConnectionID = nil
        persist(.clearHistory)
    }

    /// All rules and groups as pretty-printed JSON (session-only "until quit/restart" rules are left out).
    public func exportRulesJSON() throws -> Data {
        let exportable = rules.filter { $0.lifetime != .untilQuit && $0.lifetime != .untilRestart }
        return try RulesArchive(groups: groups, rules: exportable, appGroups: appGroups).encoded()
    }

    /// Imports rules from JSON produced by `exportRulesJSON`. Pure data decoding with validation: nothing in the file
    /// is executed or fetched; invalid files change nothing.
    @discardableResult
    public func importRules(from data: Data, mode importMode: RulesImportMode = .merge) throws -> RulesImportSummary {
        let archive = try RulesArchive.decode(data)
        var summary = RulesImportSummary(addedRules: 0, skippedRules: 0, addedGroups: 0)
        var importedRules = archive.rules
        switch importMode {
        case .replace:
            groups = archive.groups.enumerated().map { var g = $1; g.sortOrder = $0; return g }
            rules = importedRules
            appGroups = archive.appGroups
            // Make every imported group visible in the active profile.
            if var p = activeProfile { p.enabledGroupIDs = Set(groups.map(\.id)); updateProfile(p) }
            persist(.replaceRules(groups: groups, rules: rules))
            persist(.appGroups(appGroups))
            summary.addedRules = rules.count; summary.addedGroups = groups.count
        case .merge:
            var idMap: [UUID: UUID] = [:]
            for g in archive.groups {
                if let existing = groups.first(where: { $0.id == g.id || $0.name == g.name }) { idMap[g.id] = existing.id }
                else {
                    var n = g; n.sortOrder = (groups.map(\.sortOrder).max() ?? -1) + 1
                    groups.append(n); idMap[g.id] = n.id; summary.addedGroups += 1
                    persist(.groups([n]))
                    if var p = activeProfile { p.enabledGroupIDs.insert(n.id); updateProfile(p) }
                }
            }
            let known = Set(rules.map(\.id))
            importedRules = importedRules.compactMap { r in
                if known.contains(r.id) { summary.skippedRules += 1; return nil }
                var n = r; n.groupID = idMap[r.groupID] ?? r.groupID; return n
            }
            for g in archive.appGroups where !appGroups.contains(where: { $0.id == g.id }) { appGroups.append(g); persist(.appGroups([g])) }
            for var r in importedRules {
                r.sortOrder = (rules.filter { $0.groupID == r.groupID }.map(\.sortOrder).max() ?? -1) + 1
                rules.append(r); summary.addedRules += 1
            }
            persist(.rules(rules.filter { r in importedRules.contains { $0.id == r.id } }))
        }
        pushConfiguration()
        return summary
    }
}
