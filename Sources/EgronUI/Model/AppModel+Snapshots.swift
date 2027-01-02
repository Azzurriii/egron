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
        guard !restoreInProgress else { throw CocoaError(.userCancelled) }
        restoreInProgress = true
        defer { restoreInProgress = false }

        let session = commandSession
        let revision = policyWriteRevision
        let original = currentPolicy
        await withCheckedContinuation { persist(.barrier($0)) }
        guard !persistenceUnavailable else { throw CocoaError(.fileWriteUnknown) }
        let saved = try await store.readSnapshot(id, at: clock())
        try Task.checkCancellation()

        // Restore is a one-shot transaction. A failed restore must never replay later
        // in the background. The last check, COMMIT and publication cannot interleave.
        try await store.restorePolicy(saved, replacing: original, at: clock()) { [self] in
            try Task.checkCancellation()
            guard session == commandSession, revision == policyWriteRevision,
                  databaseError == nil, !persistenceUnavailable else { throw CocoaError(.userCancelled) }
        } afterCommit: { [self] in
            installRestoredPolicy(saved)
        }
    }

    private func installRestoredPolicy(_ saved: PolicySnapshot) {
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
        pushConfiguration()
    }
}
