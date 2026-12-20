import Foundation
import EgronCore

extension AppModel {
    func isSubscribed(_ rule: Rule) -> Bool { group(id: rule.groupID)?.subscription != nil }

    @discardableResult
    func importFirewall(_ policy: FirewallImport, name: String, subscription: URL? = nil) -> RuleGroup? {
        guard !policy.isEmpty else { return nil }
        var group = RuleGroup(name: name, sortOrder: (groups.map(\.sortOrder).max() ?? -1) + 1)
        let now = clock()
        if let subscription {
            guard policy.skipped.isEmpty, BlocklistDownload.subscriptionURL(subscription.absoluteString) == subscription,
                  !groups.contains(where: { $0.subscription?.url == subscription }) else { return nil }
            group.subscription = RuleSubscription(url: subscription, at: now)
        }
        groups.append(group)
        install(policy, in: group, at: now, isNew: true)
        return group
    }

    func refreshRuleGroup(_ id: UUID) async {
        guard let source = group(id: id)?.subscription, refreshingRuleGroups.insert(id).inserted else { return }
        defer { refreshingRuleGroups.remove(id) }
        let result: Result<FirewallImport, Error>
        do { result = .success(try await BlocklistDownload.ruleGroup(source.url)) }
        catch { result = .failure(error) }
        guard group(id: id)?.subscription == source else { return }
        applyRefresh(result, to: id, at: clock())
    }

    func applyRefresh(_ result: Result<FirewallImport, Error>, to id: UUID, at now: Date) {
        guard let i = groups.firstIndex(where: { $0.id == id }), var source = groups[i].subscription else { return }
        source.checkedAt = now
        do {
            let policy = try result.get()
            if let reason = policy.skipped.first { throw RulesArchive.ImportError.invalid(reason) }
            guard !policy.isEmpty else { throw RulesArchive.ImportError.invalid("Empty rule group.") }
            source.updatedAt = now
            source.lastError = nil
            groups[i].subscription = source
            install(policy, in: groups[i], at: now, isNew: false)
        } catch {
            source.lastError = String(error.localizedDescription.prefix(512))
            groups[i].subscription = source
            persist(.groups([groups[i]]))
        }
    }

    private func install(_ policy: FirewallImport, in group: RuleGroup, at now: Date, isNew: Bool) {
        let previous = rules(in: group)
        let replacement = policy.items.enumerated().map { index, item in
            let rule = item.rule(in: group.id, at: now, order: index)
            if index < previous.count {
                let old = previous[index]
                if old.action == rule.action, old.condition == rule.condition, old.isPriority == rule.isPriority,
                   old.isEnabled == rule.isEnabled, old.notes == rule.notes { return old }
            }
            return rule
        }
        let oldList = blocklists.first { $0.ruleGroupID == group.id }
        var list = oldList
        if !policy.entries.isEmpty || oldList != nil {
            // Keep the list's profile choices even when a new version has only rules.
            if list == nil {
                list = Blocklist(name: group.name, source: .ruleGroup(group.id),
                                 sortOrder: (blocklists.map(\.sortOrder).max() ?? -1) + 1)
            }
            if list?.entries != policy.entries {
                list?.entries = policy.entries
                list?.updatedAt = now
            }
        }
        guard isNew || previous != replacement || list != oldList else {
            persist(.groups([group]))
            return
        }
        rules.removeAll { $0.groupID == group.id }
        rules.append(contentsOf: replacement)
        if let list {
            if let index = blocklists.firstIndex(where: { $0.id == list.id }) { blocklists[index] = list }
            else { blocklists.append(list) }
        }
        persist(.firewall(group, replacement, list != oldList ? list : nil))
        for i in profiles.indices {
            if isNew {
                guard profiles[i].id == activeProfileID else { continue }
                profiles[i].enabledGroupIDs.insert(group.id)
            } else {
                guard oldList == nil, list != nil, profiles[i].enabledGroupIDs.contains(group.id) else { continue }
            }
            if let list { profiles[i].enabledBlocklistIDs.insert(list.id) }
            persist(.profiles([profiles[i]]))
        }
        pushConfiguration()
    }
}
