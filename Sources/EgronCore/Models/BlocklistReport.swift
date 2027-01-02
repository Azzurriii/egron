import Foundation

extension Blocklist {
    public struct ReportMatch: Identifiable, Sendable {
        public let id: Int
        public let entry: String
    }

    /// List membership, independent of which rule or list actually won. Index once
    /// per report, never on the live flow path. Preserve the monitor's recency order.
    public func report(on flows: [Connection]) async throws -> [ReportMatch] {
        guard !flows.isEmpty, !entries.isEmpty else { return [] }
        try Task.checkCancellation()
        let index = BlocklistIndex(lists: [self])
        let workers = ProcessInfo.processInfo.activeProcessorCount
        let width = (flows.count + workers - 1) / workers
        return try await withThrowingTaskGroup(of: [ReportMatch].self) { group in
            for start in stride(from: 0, to: flows.count, by: width) {
                let range = start..<min(start + width, flows.count)
                group.addTask {
                    var matches = [ReportMatch]()
                    for i in range {
                        try Task.checkCancellation()
                        guard flows[i].direction == .outgoing else { continue }
                        let endpoint = flows[i].endpoint
                        if let hit = index.match(host: endpoint.host, ip: endpoint.ip) {
                            matches.append(ReportMatch(id: i, entry: hit.entry))
                        }
                    }
                    return matches
                }
            }
            var chunks = [[ReportMatch]]()
            for try await chunk in group where !chunk.isEmpty { chunks.append(chunk) }
            return chunks.sorted { $0[0].id < $1[0].id }.flatMap { $0 }
        }
    }
}
