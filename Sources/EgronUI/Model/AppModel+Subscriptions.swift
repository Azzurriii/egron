import Foundation
import EgronCore

extension AppModel {
    /// Subscribes to the list at `url` (HTTPS only) and turns it on in the active profile. Subscribing to an address
    /// that is already a list downloads that list again. Throws when the download cannot be used; nothing is created then.
    @discardableResult
    public func subscribeToBlocklist(url: URL, name: String? = nil) async throws -> Blocklist {
        if let existing = blocklists.first(where: { $0.remoteURL == url }) {
            await refreshBlocklist(existing.id)
            if let list = blocklists.first(where: { $0.id == existing.id }) {
                if let error = list.lastError { throw NSError(domain: "io.egron", code: 3, userInfo: [NSLocalizedDescriptionKey: error]) }
                return list
            }
        }
        let parsed = try await Task.detached(priority: .userInitiated) { try await BlocklistDownload.fetch(url) }.value
        // Looked up again after the await so two overlapping subscriptions to one address cannot both create a list.
        if let i = blocklists.firstIndex(where: { $0.remoteURL == url }) {
            apply(.success(parsed), toListAt: i, at: clock())
            return blocklists[i]
        }
        let now = clock()
        var list = Blocklist(name: name ?? Self.subscriptionName(for: url),
                             summary: "A list you subscribed to. Egron downloads it again every week and keeps the last good copy if a download fails. It reads the list as data only: one domain, address or range per line.",
                             source: .remote(url: url), entries: parsed.entries, updatedAt: now,
                             sortOrder: (blocklists.map(\.sortOrder).max() ?? -1) + 1)
        list.checkedAt = now
        list.skippedLines = parsed.rejectedLines
        blocklists.append(list)
        if var p = activeProfile { p.enabledBlocklistIDs.insert(list.id); updateProfile(p) }
        persist(.blocklist(list, withEntries: true))
        pushConfiguration()
        return list
    }

    /// Downloads a subscribed list now. A failed download keeps the entries and records the error on the list.
    public func refreshBlocklist(_ id: UUID) async {
        guard let url = blocklists.first(where: { $0.id == id })?.remoteURL, !refreshingBlocklistIDs.contains(id) else { return }
        refreshingBlocklistIDs.insert(id)
        defer { refreshingBlocklistIDs.remove(id) }
        let result = await Task.detached(priority: .utility) { () -> Result<BlocklistParser.Result, Error> in
            do { return .success(try await BlocklistDownload.fetch(url)) } catch { return .failure(error) }
        }.value
        if case .failure(let error) = result, error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        // The list may have been removed, or its address changed, while it downloaded.
        guard let i = blocklists.firstIndex(where: { $0.id == id }), blocklists[i].remoteURL == url else { return }
        apply(result, toListAt: i, at: clock())
    }

    /// Starts a download for every subscribed list that is due (`BlocklistDownload.isDue`). Runs at launch and then at most hourly.
    func refreshDueBlocklists(now: Date = Date()) {
        if let last = lastSubscriptionCheck, now.timeIntervalSince(last) < 3600, now >= last { return }
        lastSubscriptionCheck = now
        for list in blocklists where BlocklistDownload.isDue(list, now: now) && !refreshingBlocklistIDs.contains(list.id) {
            let id = list.id
            Task { [weak self] in await self?.refreshBlocklist(id) }
        }
    }

    /// Records a download. New entries replace the old ones only when they differ, so the filter is sent a list again
    /// only when its content changed; a failure leaves the entries as they were.
    func apply(_ result: Result<BlocklistParser.Result, Error>, toListAt i: Int, at now: Date) {
        blocklists[i].checkedAt = now
        switch result {
        case .success(let parsed):
            blocklists[i].lastError = nil
            blocklists[i].skippedLines = parsed.rejectedLines
            if Set(parsed.entries.map(\.value)) != Set(blocklists[i].entries.map(\.value)) {
                blocklists[i].entries = parsed.entries
                blocklists[i].updatedAt = now
                persist(.blocklist(blocklists[i], withEntries: true))
                pushConfiguration()
                return
            }
        case .failure(let error):
            blocklists[i].lastError = error.localizedDescription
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
