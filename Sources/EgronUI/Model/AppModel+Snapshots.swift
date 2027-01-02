import Foundation
import EgronCore

extension AppModel {
    var currentPolicy: PolicySnapshot {
        PolicySnapshot(rules: rules, groups: groups, appGroups: appGroups, profiles: profiles,
                       activeProfileID: activeProfileID, mode: mode, blocklists: blocklists)
    }

    func saveRecoveryPoint(name: String? = nil) {
        guard isLoaded, databaseError == nil else { return }
        persist(.snapshot(currentPolicy, name, clock()))
    }

    func snapshots() async throws -> [PolicySnapshotInfo] {
        await withCheckedContinuation { persist(.barrier($0)) }
        guard !persistenceUnavailable, databaseError == nil else { throw CocoaError(.fileReadUnknown) }
        return try await store.policySnapshots()
    }

    func deleteSnapshot(_ id: String) async throws {
        try await store.deleteSnapshot(id)
    }

    func restoreSnapshot(_ id: String) async throws {
        guard isLoaded, databaseError == nil, !persistenceUnavailable else { throw CocoaError(.fileReadUnknown) }
        await withCheckedContinuation { persist(.barrier($0)) }
        guard !persistenceUnavailable else { throw CocoaError(.fileWriteUnknown) }
        let revision = analysisRevision
        let original = currentPolicy
        let saved = try await store.readSnapshot(id, at: clock())
        try Task.checkCancellation()
        // Reading large lists suspends this actor. Do not replace an edit made while we waited.
        guard revision == analysisRevision, activeProfileID == original.activeProfileID, mode == original.mode,
              blocklists.map(\.version) == original.blocklists.map(\.version),
              blocklists.map(\.status) == original.blocklists.map(\.status),
              databaseError == nil, !persistenceUnavailable else { throw CocoaError(.userCancelled) }

        pendingRuleMatches.removeAll()
        pendingBlocklistMatches.removeAll()
        dirtyRuleIDs.removeAll()
        dirtyBlocklistIDs.removeAll()
        ruleEditorRequest = nil
        selectedRuleID = nil
        rulesScope = .all
        selectedBlocklistID = nil
        selectedProfileID = nil
        rules = saved.rules
        groups = saved.groups
        appGroups = saved.appGroups
        profiles = saved.profiles
        blocklists = saved.blocklists
        activeProfileID = saved.activeProfileID
        mode = saved.mode
        persist(.restore(saved, original, clock()))
        pushConfiguration()
        await withCheckedContinuation { persist(.barrier($0)) }
        guard !persistenceUnavailable else { throw CocoaError(.fileWriteUnknown) }
    }
}
