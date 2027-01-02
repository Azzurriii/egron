import Foundation
import AppKit
import EgronCore

extension AppModel {
    // MARK: - Plumbing

    public func pushConfiguration() {
        // Say again that the change has no effect.
        if let databaseError { lastError = databaseError; return }
        let config = engineConfiguration
        scheduleVerdictReevaluation()
        watchUntilQuitApps()
        pushEncryptedDNS()
        guard let backend else { return }
        Task { await backend.apply(configuration: config) }
    }

    func fail(_ title: String, _ message: String) { lastError = ModelError(title: title, message: message) }

    // MARK: - Mode, filter, profile

    public func setMode(_ newMode: OperatingMode) {
        if let databaseError { lastError = databaseError; return }
        mode = newMode
        persist(.setting(StoreKey.mode, newMode.rawValue))
        pushConfiguration()
    }

    public func setFilterEnabled(_ enabled: Bool) {
        if let databaseError { lastError = databaseError; return }
        guard !lockdown || enabled else { return }
        filterEnabled = enabled
        persist(.setting(StoreKey.filterEnabled, enabled ? "1" : "0"))
        let config = engineConfiguration
        scheduleVerdictReevaluation()
        guard let backend else { return }
        Task { await backend.setEnabled(enabled); await backend.apply(configuration: config) }
    }

    public func switchProfile(_ id: UUID) {
        if let databaseError { lastError = databaseError; return }
        guard let p = profiles.first(where: { $0.id == id }) else { return }
        activeProfileID = id
        mode = p.mode
        persist(.setting(StoreKey.activeProfileID, id.uuidString))
        persist(.setting(StoreKey.mode, p.mode.rawValue))
        pushConfiguration()
    }

    /// Activates the matching profile, or the fallback, when automatic switching is on. The first report (at launch)
    /// only activates a profile that names the network, so the user's chosen profile survives a relaunch.
    public func networkChanged(_ context: NetworkContext) {
        let isFirst = !networkReported
        let isChange = context != network
        networkReported = true
        network = context
        // A new network often means a new place; the first report comes as the locator starts, which reads anyway.
        if isChange, !isFirst { homeLocator?.refresh() }
        guard settings.switchProfilesAutomatically, isFirst || isChange else { return }
        let target = isFirst ? profiles.sorted { $0.sortOrder < $1.sortOrder }.first { $0.matches(context) }
                             : ProfileSwitcher.select(from: profiles, for: context)
        guard let p = target, p.id != activeProfileID else { return }
        switchProfile(p.id)
    }

    // MARK: - Rules

    public func validate(_ rule: Rule) -> [RuleIssue] { RuleValidator.validate(rule) }

    /// Adds a rule at the end of its group. Returns `nil` and sets `lastError` if it is invalid.
    @discardableResult
    public func addRule(_ rule: Rule) -> Rule? {
        if let databaseError { lastError = databaseError; return nil }
        guard !isSubscribed(rule) else { return nil }
        if let issue = validate(rule).first { fail(String(localized: "Can’t create the rule"), issue.localizedText); return nil }
        var r = rule
        r.sortOrder = (rules.filter { $0.groupID == r.groupID }.map(\.sortOrder).max() ?? -1) + 1
        rules.append(r)
        persist(.rules([r]))
        pushConfiguration()
        return r
    }

    public func updateRule(_ rule: Rule) {
        guard let i = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        guard !isSubscribed(rule), !isSubscribed(rules[i]) else { return }
        if let issue = validate(rule).first { fail(String(localized: "Can’t save the rule"), issue.localizedText); return }
        // An editor or table action can hold a snapshot from before the latest tick.
        var rule = rule
        rule.matchCount = rules[i].matchCount
        rule.lastMatchedAt = rules[i].lastMatchedAt
        rules[i] = rule
        persist(.rules([rule]))
        pushConfiguration()
    }

    @discardableResult
    public func deleteRule(_ id: UUID) -> Bool {
        guard let rule = rule(id: id), !isSubscribed(rule) else { return false }
        rules.removeAll { $0.id == id }
        if selectedRuleID == id { selectedRuleID = nil }
        persist(.deleteRules([id]))
        pushConfiguration()
        return true
    }

    @discardableResult
    public func duplicateRule(_ id: UUID) -> Rule? {
        guard var r = rule(id: id) else { return nil }
        r.id = UUID(); r.matchCount = 0; r.lastMatchedAt = nil; r.createdAt = Date()
        if !r.name.isEmpty { r.name += " copy" }
        return addRule(r)
    }

    public func toggleRule(_ id: UUID) {
        guard let i = rules.firstIndex(where: { $0.id == id }) else { return }
        guard !isSubscribed(rules[i]) else { return }
        rules[i].isEnabled.toggle()
        persist(.rules([rules[i]]))
        pushConfiguration()
    }

    public func setRuleEnabled(_ id: UUID, _ enabled: Bool) {
        guard let i = rules.firstIndex(where: { $0.id == id }), rules[i].isEnabled != enabled else { return }
        toggleRule(id)
    }

    public func setRuleAction(_ id: UUID, _ action: RuleAction) {
        guard var r = rule(id: id) else { return }
        r.action = action
        updateRule(r)
    }

    /// Reorders rules inside a group. Order is display-only; precedence never depends on it.
    public func moveRules(in group: RuleGroup, fromOffsets: IndexSet, toOffset: Int) {
        guard self.group(id: group.id)?.subscription == nil else { return }
        var ordered = rules(in: group)
        ordered.move(fromOffsets: fromOffsets, toOffset: toOffset)
        for (i, r) in ordered.enumerated() { if let idx = rules.firstIndex(where: { $0.id == r.id }) { rules[idx].sortOrder = i } }
        persist(.rules(ordered.compactMap { rule(id: $0.id) }))
    }

    public func moveRule(_ id: UUID, toGroup groupID: UUID) {
        guard var r = rule(id: id), group(id: groupID) != nil, r.groupID != groupID else { return }
        r.groupID = groupID
        r.sortOrder = (rules.filter { $0.groupID == groupID }.map(\.sortOrder).max() ?? -1) + 1
        updateRule(r)
    }

    /// Updates the rule previously created for the same app, host and port, or creates one in "My Rules".
    @discardableResult
    public func setDecision(_ action: RuleAction, for c: Connection) -> Rule? {
        let ref = c.app.ref()
        let server: ServerMatcher = c.endpoint.host.map { .host($0) } ?? CIDR(c.endpoint.ip).map { .cidr($0) } ?? .any
        let cond = RuleCondition(app: .app(ref), server: server, port: .single(c.endpoint.port), transport: .any,
                                 direction: c.direction == .incoming ? .incoming : .outgoing)
        let stored: Rule
        if var existing = rules.first(where: { !isSubscribed($0) && $0.condition == cond && $0.lifetime == .forever }) {
            existing.action = action
            updateRule(existing)
            stored = existing
        } else {
            guard let g = defaultGroup else { fail(String(localized: "No rule group"), String(localized: "Create a rule group first.")); return nil }
            guard let added = addRule(Rule(action: action, condition: cond, groupID: g.id)) else { return nil }
            stored = added
        }
        reevaluateVerdictNow(ofFlow: c.id)
        return stored
    }

    // MARK: - Rule groups

    @discardableResult
    public func addGroup(name: String, color: GroupColor = .blue) -> RuleGroup {
        let g = RuleGroup(name: name, color: color, sortOrder: (groups.map(\.sortOrder).max() ?? -1) + 1)
        groups.append(g)
        persist(.groups([g]))
        // Enable the new group in the active profile so its rules take effect.
        if var p = activeProfile { p.enabledGroupIDs.insert(g.id); updateProfile(p) }
        return g
    }

    public func updateGroup(_ group: RuleGroup) {
        guard let i = groups.firstIndex(where: { $0.id == group.id }) else { return }
        guard groups[i].subscription == group.subscription else { return }
        if group.subscription != nil, groups[i].name != group.name || groups[i].color != group.color { return }
        groups[i] = group
        persist(.groups([group]))
        pushConfiguration()
    }

    @discardableResult
    public func deleteGroup(_ id: UUID) -> Bool {
        guard group(id: id) != nil else { return false }
        let doomed = rules.filter { $0.groupID == id }.map(\.id)
        rules.removeAll { $0.groupID == id }
        groups.removeAll { $0.id == id }
        if let list = blocklists.first(where: { $0.ruleGroupID == id }) { removeBlocklist(list.id) }
        if rulesScope == .group(id) { rulesScope = .all }
        for i in profiles.indices where profiles[i].enabledGroupIDs.remove(id) != nil { persist(.profiles([profiles[i]])) }
        persist(.deleteRules(doomed)); persist(.deleteGroup(id))
        pushConfiguration()
        return true
    }

    // MARK: - Apple Services

    /// True when the built-in Apple Services group, or any rule for Apple services, exists.
    public var hasAppleServices: Bool {
        groups.contains { $0.id == AppleServices.groupID } || rules.contains { $0.condition.app == .appleServices }
    }

    /// Answers the one-time offer an existing user gets: creates the Apple Services group, enabled in every profile.
    public func acceptAppleServicesOffer() {
        appleServicesOfferPending = false
        if !hasAppleServices { insertAppleServices() }
        persist(.setting(StoreKey.appleServicesOffered, "1"))
        pushConfiguration()
    }

    public func declineAppleServicesOffer() {
        appleServicesOfferPending = false
        persist(.setting(StoreKey.appleServicesOffered, "1"))
    }

    func insertAppleServices() {
        let g = AppleServices.group(sortOrder: (groups.map(\.sortOrder).max() ?? -1) + 1)
        let r = AppleServices.rule(createdAt: clock())
        groups.append(g)
        rules.append(r)
        persist(.groups([g])); persist(.rules([r]))
        for i in profiles.indices {
            profiles[i].enabledGroupIDs.insert(g.id)
            persist(.profiles([profiles[i]]))
        }
        persist(.setting(StoreKey.appleServicesOffered, "1"))
    }

    /// An Apple services rule whose server can be switched between any server and Apple domains.
    public func canLimitToAppleDomains(_ rule: Rule) -> Bool {
        rule.condition.app == .appleServices && (rule.condition.server == .any || rule.condition.server == .appleDomains)
    }

    /// "Only Apple domains": narrows an Apple services rule to `AppleServices.domains`, or widens it back to any server.
    public func setOnlyAppleDomains(_ ruleID: UUID, _ on: Bool) {
        guard var r = rule(id: ruleID), canLimitToAppleDomains(r) else { return }
        r.condition.server = on ? .appleDomains : .any
        updateRule(r)
    }

    public func setGroupEnabled(_ id: UUID, _ enabled: Bool) {
        guard var g = group(id: id) else { return }
        g.isEnabled = enabled
        updateGroup(g)
    }

    // MARK: - Application groups

    @discardableResult
    public func addAppGroup(name: String, members: [AppRef] = []) -> AppGroup {
        let members = members.map(\.unpinned)
        let g = AppGroup(name: name, members: members)
        appGroups.append(g)
        persist(.appGroups([g]))
        pushConfiguration()
        return g
    }

    public func updateAppGroup(_ group: AppGroup) {
        var group = group
        group.members = group.members.map(\.unpinned)
        guard let i = appGroups.firstIndex(where: { $0.id == group.id }) else { return }
        appGroups[i] = group
        persist(.appGroups([group]))
        pushConfiguration()
    }

    /// Rules targeting the group are deleted with it when `deletingRules` is true; otherwise nothing is deleted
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

    @discardableResult
    public func setAppWideDecision(_ action: RuleAction, for app: AppIdentity) -> Rule? {
        if var existing = appWideRule(for: app, action: action) {
            existing.action = action
            existing.isEnabled = true
            updateRule(existing)
            return existing
        }
        guard let g = defaultGroup else { fail(String(localized: "No rule group"), String(localized: "Create a rule group first.")); return nil }
        return addRule(Rule(action: action, condition: appWideCondition(for: app, action: action), groupID: g.id))
    }

    // MARK: - Profiles

    @discardableResult
    public func addProfile(name: String) -> Profile {
        let p = Profile(name: name, autoSwitch: false, enabledGroupIDs: Set(groups.filter(\.isEnabled).map(\.id)),
                        enabledBlocklistIDs: Set(blocklists.filter(\.isEnabled).map(\.id)), sortOrder: (profiles.map(\.sortOrder).max() ?? -1) + 1)
        profiles.append(p)
        persist(.profiles([p]))
        return p
    }

    /// Exactly one profile is the fallback: marking this one clears the others; clearing the current fallback is ignored.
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
            // Only editing the profile's mode changes the operating mode; the menu bar may have set another one.
            if modeEdited { mode = p.mode; persist(.setting(StoreKey.mode, p.mode.rawValue)) }
            pushConfiguration()
        }
    }

    public func deletionBlocker(for profile: Profile) -> String? {
        if profiles.count <= 1 { return String(localized: "The last profile can’t be deleted.") }
        if profile.id == activeProfileID { return String(localized: "“\(profile.name)” is active. Activate another profile before deleting it.") }
        if profile.isFallback { return String(localized: "“\(profile.name)” is the fallback profile. Make another profile the fallback before deleting it.") }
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

    @discardableResult
    public func deleteProfile(_ id: UUID) -> Bool {
        guard let profile = profiles.first(where: { $0.id == id }), deletionBlocker(for: profile) == nil else { return false }
        profiles.removeAll { $0.id == id }
        persist(.deleteProfile(id))
        return true
    }

    public func setGroup(_ groupID: UUID, enabled: Bool, in profileID: UUID) {
        guard var p = profiles.first(where: { $0.id == profileID }) else { return }
        if enabled { p.enabledGroupIDs.insert(groupID) } else { p.enabledGroupIDs.remove(groupID) }
        updateProfile(p)
    }

    public func setBlocklist(_ listID: UUID, enabled: Bool, in profileID: UUID) {
        guard var p = profiles.first(where: { $0.id == profileID }) else { return }
        if enabled { p.enabledBlocklistIDs.insert(listID) } else { p.enabledBlocklistIDs.remove(listID) }
        updateProfile(p)
    }

    public func addCurrentNetwork(to profileID: UUID) {
        guard let ssid = network.ssid, var p = profiles.first(where: { $0.id == profileID }), !p.wifiNetworks.contains(ssid) else { return }
        p.wifiNetworks.append(ssid)
        updateProfile(p)
    }

    // MARK: - Blocklists

    public func toggleBlocklist(_ id: UUID) {
        guard let i = blocklists.firstIndex(where: { $0.id == id }) else { return }
        setBlocklistStatus(id, blocklists[i].isEnabled ? .off : .on)
    }

    func setBlocklistStatus(_ id: UUID, _ status: BlocklistStatus) {
        guard databaseError == nil, let i = blocklists.firstIndex(where: { $0.id == id }),
              blocklists[i].status != status else { return }
        let wasEnabled = blocklists[i].isEnabled
        blocklists[i].status = status
        persist(.blocklist(blocklists[i], withEntries: false))
        if wasEnabled != blocklists[i].isEnabled { pushConfiguration() }
    }

    /// Reads the file as data only. Re-importing a file that is already a list replaces its entries.
    @discardableResult
    public func importBlocklist(url: URL, reportOnly: Bool = false) async throws -> Blocklist {
        let name = url.lastPathComponent
        let path = Self.normalizedPath(url.path)
        let parsed = try await Task.detached(priority: .userInitiated) { () throws -> BlocklistParser.Result in
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            if let size = values.fileSize, size > BlocklistParser.maxBytes { throw CocoaError(.fileReadTooLarge) }
            let data = try Data(contentsOf: url)
            return BlocklistParser.parse(String(decoding: data, as: UTF8.self))
        }.value
        if parsed.isOverLimit {
            throw NSError(domain: "io.egron", code: 4, userInfo: [NSLocalizedDescriptionKey: String(localized: "“\(name)” has more than \(BlocklistParser.maxEntries) entries.")])
        }
        guard !parsed.entries.isEmpty else {
            throw NSError(domain: "io.egron", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "“\(name)” has no valid domains, addresses or ranges.")])
        }
        // Looked up after the await so two overlapping imports of one file cannot both create a list.
        if let i = blocklists.firstIndex(where: { if case .imported(let p) = $0.source { Self.normalizedPath(p) == path } else { false } }) {
            if parsed.hasSameEntries(as: blocklists[i].entries) {
                if blocklists[i].skippedLines != parsed.rejectedLines {
                    blocklists[i].skippedLines = parsed.rejectedLines
                    persist(.blocklist(blocklists[i], withEntries: false))
                }
                return blocklists[i]
            }
            blocklists[i].entries = parsed.entries
            blocklists[i].updatedAt = Date()
            blocklists[i].skippedLines = parsed.rejectedLines
            persist(.blocklist(blocklists[i], withEntries: true))
            pushConfiguration()
            return blocklists[i]
        }
        var list = Blocklist(name: name, summary: "A plain-text list you imported. Egron reads it as data only: one domain, address or range per line. Import the file again to refresh the list.",
                             source: .imported(path: path), entries: parsed.entries, updatedAt: Date(),
                             sortOrder: (blocklists.map(\.sortOrder).max() ?? -1) + 1)
        if reportOnly { list.status = .reportOnly }
        list.skippedLines = parsed.rejectedLines
        blocklists.append(list)
        if var p = activeProfile { p.enabledBlocklistIDs.insert(list.id); updateProfile(p) }
        persist(.blocklist(list, withEntries: true))
        pushConfiguration()
        return list
    }

    private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    public func exportBlocklist(_ id: UUID, to url: URL) throws {
        guard let list = blocklists.first(where: { $0.id == id }) else {
            throw NSError(domain: "io.egron", code: 2, userInfo: [NSLocalizedDescriptionKey: String(localized: "The list no longer exists.")])
        }
        try (list.entries.map(\.value).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// The built-in Known Trackers list cannot be removed, only turned off.
    public func removeBlocklist(_ id: UUID) {
        guard blocklists.first(where: { $0.id == id })?.isBuiltIn != true else { return }
        blocklists.removeAll { $0.id == id }
        for i in profiles.indices where profiles[i].enabledBlocklistIDs.remove(id) != nil { persist(.profiles([profiles[i]])) }
        if selectedBlocklistID == id { selectedBlocklistID = nil }
        persist(.deleteBlocklist(id))
        pushConfiguration()
    }

    // MARK: - Alerts

    /// Creates the rule the decision implies, unless it is "Once", tells the backend and dequeues the alert and its duplicates.
    public func resolveAlert(_ alert: PendingAlert, decision: AlertDecision) async {
        let answered = alertQueue?.resolve(alert) ?? [alert]
        // Allowing a program that changed since its rules were made moves those rules to the new build. When they
        // now decide the connection as answered, no further rule is needed.
        let repinned = decision.action == .allow ? repinChangedProgramRules(for: alert.app) : []
        let settled = !repinned.isEmpty && evaluate(alert.request).map { $0.action == decision.action && $0.isExplicit } == true
        if !settled, let g = defaultGroup, let rule = decision.makeRule(for: alert, groupID: g.id, now: clock()) { addRule(rule) }
        if decision.remember == .untilQuit { for a in answered { if let pid = a.pid { watchProcess(pid, of: a.app) } } }
        guard let backend else { return }
        for a in answered { await backend.resolve(alert: a, decision: decision) }
    }

    /// Answers every queued alert with the same choice, sharing identical rules and skipping ones that already exist.
    public func resolveAllAlerts(decision: AlertDecision) async {
        let queued = pendingAlerts
        guard !queued.isEmpty else { return }
        var answered: [PendingAlert] = []
        var made: [Rule] = []
        // One moment for every rule, so timed answers to the same server share one rule.
        let now = clock()
        for alert in queued {
            answered += alertQueue?.resolve(alert) ?? [alert]
            // As in `resolveAlert`: a changed program's rules move to the new build, and may decide it already.
            if decision.action == .allow, !repinChangedProgramRules(for: alert.app).isEmpty,
               evaluate(alert.request).map({ $0.action == decision.action && $0.isExplicit }) == true { continue }
            guard let g = defaultGroup, let rule = decision.makeRule(for: alert, groupID: g.id, now: now) else { continue }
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
        if decision.remember == .untilQuit { for a in answered { if let pid = a.pid { watchProcess(pid, of: a.app) } } }
        guard let backend else { return }
        for a in answered { await backend.resolve(alert: a, decision: decision) }
    }

    public func quickResolve(_ alert: PendingAlert, _ action: RuleAction) async {
        var d = AlertDecision(action: action, serverScope: settings.defaultAlertScope, portScope: .one, remember: settings.defaultAlertRemember)
        if d.remember == .once { d.remember = .forever }
        await resolveAlert(alert, decision: d)
    }

    /// The rule already exists, so only the queue and the backend are told; skipped when the rule is `.ask`.
    func answerAlert(_ alert: PendingAlert, savedRuleAction action: RuleAction) {
        guard action != .ask, pendingAlerts.contains(where: { $0.id == alert.id }) else { return }
        let answered = alertQueue?.resolve(alert) ?? []
        guard let backend else { return }
        let decision = AlertDecision(action: action)
        Task { for a in answered { await backend.resolve(alert: a, decision: decision) } }
    }

    public func showNextAlert() { alertQueue?.showNext() }
    public func showPreviousAlert() { alertQueue?.showPrevious() }

    // MARK: - Rule editor

    public func presentNewRuleEditor(for connection: Connection? = nil) {
        guard let g = defaultGroup else { fail(String(localized: "No rule group"), String(localized: "Create a rule group first.")); return }
        var rule = Rule(action: .allow, condition: RuleCondition(), groupID: g.id)
        var context: String?
        if let c = connection {
            rule.condition = RuleCondition(app: .app(c.app.ref()),
                                           server: c.endpoint.host.map { .domain(DomainName.baseDomain(of: $0)) } ?? CIDR(c.endpoint.ip).map { .cidr($0) } ?? .any,
                                           port: .single(c.endpoint.port), direction: c.direction == .incoming ? .incoming : .outgoing)
            context = String(localized: "From the connection to \(c.endpoint.displayHost)")
        }
        openRuleEditor(RuleEditorRequest(rule: rule, isNew: true, context: context))
    }

    public func presentNewRuleEditor(for alert: PendingAlert, decision: AlertDecision? = nil) {
        guard let g = defaultGroup else { fail(String(localized: "No rule group"), String(localized: "Create a rule group first.")); return }
        let d = decision ?? AlertDecision(action: .allow, serverScope: settings.defaultAlertScope, portScope: .one, remember: .forever)
        let rule = d.makeRule(for: alert, groupID: g.id)
            ?? Rule(action: d.action, condition: RuleCondition(app: .app(alert.app.ref()), server: .host(alert.endpoint.displayHost), port: .single(alert.endpoint.port)), groupID: g.id)
        openRuleEditor(RuleEditorRequest(rule: rule, isNew: true, context: String(localized: "From the connection to \(alert.endpoint.displayHost)"), alert: alert))
    }

    public func presentNewRuleEditor(forApp app: AppIdentity) {
        guard let g = defaultGroup else { fail(String(localized: "No rule group"), String(localized: "Create a rule group first.")); return }
        let rule = Rule(action: .allow, condition: RuleCondition(app: .app(app.ref()), direction: .outgoing), groupID: g.id)
        openRuleEditor(RuleEditorRequest(rule: rule, isNew: true, context: String(localized: "For \(app.name)", comment: "Under the title of the rule editor. The value is an application.")))
    }

    public func presentRuleEditor(editing rule: Rule) {
        guard !isSubscribed(rule) else { return }
        openRuleEditor(RuleEditorRequest(rule: rule, isNew: false, context: nil))
    }

    /// Shows `request` in the rule editor window, replacing whatever it was editing.
    func openRuleEditor(_ request: RuleEditorRequest) {
        ruleEditorRequest = request
        ruleEditorOpener?()
    }

    @discardableResult
    public func commitRuleEditor(_ request: RuleEditorRequest) -> Bool {
        if isSubscribed(request.rule) || !validate(request.rule).isEmpty { return false }
        if request.isNew { guard addRule(request.rule) != nil else { return false } } else { updateRule(request.rule) }
        selectedRuleID = request.rule.id
        ruleEditorRequest = nil
        if let alert = request.alert { answerAlert(alert, savedRuleAction: request.rule.action) }
        return true
    }

    public func dismissRuleEditor() { ruleEditorRequest = nil }

    // MARK: - Navigation

    public func select(_ route: Route) {
        if self.route != route { searchText = "" }
        self.route = route
        rememberRoute()
    }

    /// The sidebar row for the current screen: a rule group while the Rules screen shows one, otherwise the route.
    var sidebarItem: SidebarItem {
        if route == .rules, case .group(let id) = rulesScope, group(id: id) != nil { return .ruleGroup(id) }
        return .route(route)
    }

    /// Picking Rules itself lists every rule; picking a group under it lists that group's rules.
    func select(_ item: SidebarItem) {
        switch item {
        case .route(let r):
            if r == .rules { rulesScope = .all }
            select(r)
        case .ruleGroup(let id):
            rulesScope = .group(id)
            select(.rules)
        }
    }

    func rememberRoute() { UserDefaults.standard.set(route.rawValue, forKey: AppModel.lastRouteKey) }

    /// Opens the main window if closed. Going to the Network Monitor with a search term also resets its filters and
    /// the time selection, so what was searched for is listed.
    public func navigate(to route: Route, search: String = "") {
        if self.route != route || !search.isEmpty { searchText = search }
        if route == .networkMonitor && !search.isEmpty { monitorFilter = MonitorFilter(); timeSelection = nil }
        self.route = route
        rememberRoute()
        windowOpener?()
    }

    public func showInMonitor(_ c: Connection) {
        selectedConnectionID = c.id
        navigate(to: .networkMonitor, search: c.endpoint.displayHost)
    }

    public func showDeniedInMonitor() {
        monitorFilter = MonitorFilter()
        monitorFilter.decision = .denied
        timeSelection = nil
        if !connectionsInRange(monitorRange).contains(where: \.isDenied), let denied = connections.first(where: \.isDenied),
           let wider = TrafficRange.monitorRanges.first(where: { $0.duration >= Date().timeIntervalSince(denied.lastSeen) }) {
            monitorRange = wider
        }
        navigate(to: .networkMonitor)
        searchText = ""
    }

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

    // MARK: - Settings, history, import/export

    public func updateSettings(_ change: (inout AppSettings) -> Void) {
        var updated = settings
        change(&updated)
        if updated.launchAtLogin != settings.launchAtLogin { updated.launchAtLogin = applyLoginItem(updated.launchAtLogin) }
        guard updated != settings else { return }   // no-op writes must not invalidate observers
        if updated.showLocations != settings.showLocations {
            dataVersion &+= 1
            if !updated.showLocations && monitorGrouping == .countries { monitorGrouping = .apps }
        }
        let alertsSwitchedOff = settings.showAlerts && !updated.showAlerts
        let allowancesChanged = updated.allowIncomingFromLocalNetwork != settings.allowIncomingFromLocalNetwork
            || updated.deniesWhenNoAppToAsk != settings.deniesWhenNoAppToAsk
        let homeSourceChanged = updated.homeLocationSource != settings.homeLocationSource
        settings = updated
        if allowancesChanged { pushConfiguration() }
        if homeSourceChanged { syncHomeLocator() } else { refreshHomeLocation() }
        if alertsSwitchedOff, let queue = alertQueue {
            releaseUnasked(queue.alerts.flatMap { queue.resolve($0) })
        }
        persist(.appSettings(settings))
        onSettingsChanged?(settings)
        pushEncryptedDNS()
    }

    /// Returns whether the login item is now on; a failure goes to `lastError` and leaves the system's state.
    private func applyLoginItem(_ on: Bool) -> Bool {
        do { try loginItem.setEnabled(on) }
        catch {
            fail(on ? String(localized: "Couldn’t open Egron at login") : String(localized: "Couldn’t remove Egron from login items"), error.localizedText)
        }
        loginItemStatus = loginItem.status
        return loginItemStatus.isOn
    }

    /// The user can remove the login item in System Settings at any time; call when the Settings screen appears.
    public func syncLoginItem() {
        loginItemStatus = loginItem.status
        guard settings.launchAtLogin != loginItemStatus.isOn else { return }
        settings.launchAtLogin = loginItemStatus.isOn
        persist(.appSettings(settings))
    }

    public var geoIPFolderURL: URL {
        Store.defaultURL().deletingLastPathComponent().appendingPathComponent("GeoIP", isDirectory: true)
    }

    public func revealGeoIPFolder() {
        let folder = geoIPFolderURL
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        } catch {
            fail(String(localized: "Couldn’t open the GeoIP folder"), error.localizedText)
        }
    }

    /// Only the network name is read here, never the location (`HomeLocator` reads that, and only when the user
    /// chose Location Services for the map). Call only from a button the user pressed.
    public func requestWiFiNameAccess() { networkWatcher?.requestAccess() }

    public func openLocationPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") { NSWorkspace.shared.open(url) }
    }

    public func openLoginItemSettings() { loginItem.openSystemSettings() }

    public func clearHistory() {
        flows.removeAll(); dirtyFlowIDs.removeAll(); flowChanges = FlowChanges(); connections = []
        ledger.removeAll()
        pendingRuleMatches.removeAll(); pendingBlocklistMatches.removeAll()
        for i in blocklists.indices { blocklists[i].blockedToday = 0; dirtyBlocklistIDs.insert(blocklists[i].id) }
        var reset = rules
        for i in reset.indices {
            reset[i].matchCount = 0
            reset[i].lastMatchedAt = nil
            dirtyRuleIDs.insert(reset[i].id)
        }
        rules = reset
        selectedConnectionID = nil
        persist(.clearHistory)
    }

    public func exportRulesJSON() throws -> Data {
        try RulesArchive.export(groups: groups, rules: rules, appGroups: appGroups)
    }

    /// The file is decoded and validated as data only; an invalid file changes nothing.
    @discardableResult
    public func importRules(from data: Data, mode importMode: RulesImportMode = .merge) throws -> RulesImportSummary {
        let archive = try RulesArchive.decode(data)
        if importMode == .merge {
            return applyMerge(mergeAdditions(archive), total: archive.rules.count)
        }
        return replaceRules(archive)
    }

    // Resolve destinations and duplicates once so approval and saving use the same changes.
    func mergeAdditions(_ archive: RulesArchive) -> RulesArchive {
        var additions = RulesArchive(groups: [], rules: [])
        var destinations = groups
        var idMap: [UUID: UUID] = [:]
        for group in archive.groups {
            if let existing = destinations.first(where: { $0.id == group.id || ($0.subscription == nil && $0.name == group.name) }) {
                idMap[group.id] = existing.id
            } else {
                destinations.append(group)
                additions.groups.append(group)
                idMap[group.id] = group.id
            }
        }
        let known = Set(rules.map(\.id))
        additions.rules = archive.rules.compactMap { rule in
            guard !known.contains(rule.id) else { return nil }
            var copy = rule
            copy.groupID = idMap[rule.groupID] ?? rule.groupID
            return isSubscribed(copy) ? nil : copy
        }
        var knownApps = Set(appGroups.map(\.id))
        additions.appGroups = archive.appGroups.filter { knownApps.insert($0.id).inserted }
        return additions
    }

    private func replaceRules(_ archive: RulesArchive) -> RulesImportSummary {
        let removed = Set(blocklists.compactMap { $0.ruleGroupID == nil ? nil : $0.id })
        blocklists.removeAll { removed.contains($0.id) }
        if let selectedBlocklistID, removed.contains(selectedBlocklistID) { self.selectedBlocklistID = nil }
        let previousGroupIDs = Set(groups.map(\.id))
        groups = archive.groups.enumerated().map { var g = $1; g.sortOrder = $0; return g }
        rules = archive.rules
        appGroups = archive.appGroups
        // Every profile, not only the active one: a profile left naming only the replaced groups would apply no
        // rule at all once it becomes active. A group kept by id keeps each profile's choice; new groups are on.
        let importedIDs = Set(groups.map(\.id))
        let added = importedIDs.subtracting(previousGroupIDs)
        profiles = profiles.map { profile in
            var p = profile
            p.enabledGroupIDs.formIntersection(importedIDs)
            p.enabledGroupIDs.formUnion(added)
            p.enabledBlocklistIDs.subtract(removed)
            return p
        }
        persist(.replaceRules(groups: groups, rules: rules, appGroups: appGroups, profiles: profiles, removingBlocklists: removed))
        pushConfiguration()
        return RulesImportSummary(addedRules: rules.count, skippedRules: 0, addedGroups: groups.count)
    }

    func applyMerge(_ additions: RulesArchive, total: Int) -> RulesImportSummary {
        for var group in additions.groups {
            group.sortOrder = (groups.map(\.sortOrder).max() ?? -1) + 1
            groups.append(group)
            persist(.groups([group]))
            if var p = activeProfile { p.enabledGroupIDs.insert(group.id); updateProfile(p) }
        }
        for group in additions.appGroups {
            appGroups.append(group)
            persist(.appGroups([group]))
        }
        var importedRules = additions.rules
        if !importedRules.isEmpty {
            var lastOrder = Dictionary(rules.map { ($0.groupID, $0.sortOrder) }, uniquingKeysWith: max)
            for i in importedRules.indices {
                let id = importedRules[i].groupID
                let last = lastOrder[id] ?? -1
                let order = last == Int.max ? last : last + 1
                importedRules[i].sortOrder = order
                lastOrder[id] = order
            }
            rules.append(contentsOf: importedRules)
            persist(.rules(importedRules))
        }
        pushConfiguration()
        return RulesImportSummary(addedRules: importedRules.count, skippedRules: total - importedRules.count,
                                  addedGroups: additions.groups.count)
    }
}
