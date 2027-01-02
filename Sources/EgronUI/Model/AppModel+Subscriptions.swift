import Foundation
import EgronCore

extension AppModel {
    /// Subscribes to the list at `url` (HTTPS only) and turns it on in the active profile. Subscribing to an address
    /// that is already a list downloads that list again. Throws when the download cannot be used; nothing is created then.
    @discardableResult
    public func subscribeToBlocklist(url: URL, name: String? = nil, reportOnly: Bool = false) async throws -> Blocklist {
        if let existing = blocklists.first(where: { $0.remoteURL == url }) {
            await refreshBlocklist(existing.id)
            if let list = blocklists.first(where: { $0.id == existing.id }) {
                if let error = list.lastError { throw NSError(domain: "io.egron", code: 3, userInfo: [NSLocalizedDescriptionKey: error]) }
                return list
            }
        }
        let update = try await Task.detached(priority: .userInitiated) {
            try await BlocklistDownload.check(url, ifNoneMatch: nil)
        }.value
        guard case .downloaded(let parsed, let tag) = update else { throw BlocklistDownload.Failure.http(304) }
        // Looked up again after the await so two overlapping subscriptions to one address cannot both create a list.
        if let i = blocklists.firstIndex(where: { $0.remoteURL == url }) {
            apply(.success(update), toListAt: i, at: clock())
            return blocklists[i]
        }
        let now = clock()
        var list = Blocklist(name: name ?? Self.subscriptionName(for: url),
                             summary: "A list you subscribed to. Egron downloads it again every week and keeps the last good copy if a download fails. It reads the list as data only: one domain, address or range per line.",
                             source: .remote(url: url), entries: parsed.entries, updatedAt: now,
                             sortOrder: (blocklists.map(\.sortOrder).max() ?? -1) + 1)
        if reportOnly { list.status = .reportOnly }
        list.checkedAt = now
        list.eTag = tag
        list.skippedLines = parsed.rejectedLines
        blocklists.append(list)
        if var p = activeProfile { p.enabledBlocklistIDs.insert(list.id); updateProfile(p) }
        persist(.blocklist(list, withEntries: true))
        pushConfiguration()
        return list
    }

    /// Downloads a subscribed list now and records the result with `apply`.
    public func refreshBlocklist(_ id: UUID, confirmReduction: ((Blocklist, Int) -> Bool)? = nil) async {
        guard let list = blocklists.first(where: { $0.id == id }), let url = list.remoteURL,
              !refreshingBlocklistIDs.contains(id) else { return }
        let tag = list.entries.isEmpty ? nil : list.eTag
        refreshingBlocklistIDs.insert(id)
        defer { refreshingBlocklistIDs.remove(id) }
        let result = await Task.detached(priority: .utility) { () -> Result<BlocklistDownload.Update, Error> in
            do { return .success(try await BlocklistDownload.check(url, ifNoneMatch: tag)) } catch { return .failure(error) }
        }.value
        if case .failure(let error) = result, error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        // The list may have been removed, or its address changed, while it downloaded.
        guard let i = blocklists.firstIndex(where: { $0.id == id }), blocklists[i].remoteURL == url, blocklists[i].version == list.version else { return }
        apply(result, toListAt: i, at: clock(), confirmReduction: confirmReduction)
    }

    /// Starts a download for every subscribed list that is due (`BlocklistDownload.isDue`). Runs at launch and then once a minute.
    func refreshDueBlocklists(now: Date = Date()) {
        for group in groups where group.subscription?.isDue(at: now) == true && !refreshingRuleGroups.contains(group.id) {
            Task { [weak self] in await self?.refreshRuleGroup(group.id) }
        }
        for list in blocklists where BlocklistDownload.isDue(list, now: now) && !refreshingBlocklistIDs.contains(list.id) {
            let id = list.id
            Task { [weak self] in await self?.refreshBlocklist(id) }
        }
    }

    /// Records a download. New entries replace the old ones only when they differ, so the filter is sent a list again
    /// only when its content changed; a failure leaves the entries as they were.
    func apply(_ result: Result<BlocklistDownload.Update, Error>, toListAt i: Int, at now: Date,
               confirmReduction: ((Blocklist, Int) -> Bool)? = nil) {
        blocklists[i].checkedAt = now
        switch result {
        case .success(.notModified):
            blocklists[i].lastError = nil
        case .success(.downloaded(let parsed, let tag)):
            // A truncated file can still parse. Keep the old validator so the next check can recover.
            let list = blocklists[i]
            if list.entryCount >= 10, parsed.entries.count * 2 < list.entryCount {
                let approved = confirmReduction?(list, parsed.entries.count) ?? false
                // A modal confirmation can run the event loop.
                guard blocklists.indices.contains(i), blocklists[i].version == list.version,
                      blocklists[i].remoteURL == list.remoteURL else { return }
                guard approved else {
                    blocklists[i].lastError = String(localized: "The download contains fewer than half the previous entries. Choose Update Now to review it.")
                    break
                }
            }
            blocklists[i].lastError = nil
            blocklists[i].eTag = tag
            blocklists[i].skippedLines = parsed.rejectedLines
            if !parsed.hasSameEntries(as: blocklists[i].entries) {
                blocklists[i].entries = parsed.entries
                blocklists[i].updatedAt = now
                persist(.blocklist(blocklists[i], withEntries: true))
                pushConfiguration()
                return
            }
        case .failure(let error):
            blocklists[i].lastError = error.localizedText
            log.error("Blocklist download failed: \(error.localizedDescription, privacy: .public)")
        }
        persist(.blocklist(blocklists[i], withEntries: false))
    }

    /// "light.txt" from raw.githubusercontent.com reads poorly; the host and file name together say where a list is from.
    static func subscriptionName(for url: URL) -> String {
        let file = url.lastPathComponent
        let host = url.host() ?? url.absoluteString
        return file.isEmpty || file == "/" ? host : "\(file) (\(host))"
    }
}
