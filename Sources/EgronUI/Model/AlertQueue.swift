import Foundation
import Observation
import EgronCore

/// Connections waiting for the user's decision. An alert for the same application, server and port as a queued one is
/// folded into it so one answer resolves every held connection. Beyond `capacity`, new alerts go to `onOverflow`.
@Observable
public final class AlertQueue: AlertQueueing {
    public private(set) var alerts: [PendingAlert] = []
    public private(set) var currentIndex: Int = 0

    @ObservationIgnored private var duplicates: [UUID: [PendingAlert]] = [:]
    @ObservationIgnored private var indexByKey: [String: UUID] = [:]
    @ObservationIgnored private var knownIDs: Set<UUID> = []
    @ObservationIgnored public let capacity: Int
    @ObservationIgnored public var onOverflow: ((PendingAlert) -> Void)?

    public init(capacity: Int = 200) { self.capacity = max(1, capacity) }

    public var current: PendingAlert? { alerts.indices.contains(currentIndex) ? alerts[currentIndex] : nil }

    public func enqueue(_ alert: PendingAlert) {
        guard !knownIDs.contains(alert.id) else { return }
        let key = alert.dedupeKey
        if let primaryID = indexByKey[key], let i = alerts.firstIndex(where: { $0.id == primaryID }) {
            alerts[i].attemptCount += max(1, alert.attemptCount)
            duplicates[primaryID, default: []].append(alert)
            knownIDs.insert(alert.id)
            return
        }
        guard alerts.count < capacity else { onOverflow?(alert); return }
        alerts.append(alert)
        indexByKey[key] = alert.id
        knownIDs.insert(alert.id)
    }

    @discardableResult
    public func resolve(_ alert: PendingAlert) -> [PendingAlert] {
        guard let i = alerts.firstIndex(where: { $0.id == alert.id }) else {
            for (primaryID, list) in duplicates {
                if let j = list.firstIndex(where: { $0.id == alert.id }) {
                    duplicates[primaryID]?.remove(at: j)
                    knownIDs.remove(alert.id)
                    if let p = alerts.firstIndex(where: { $0.id == primaryID }) { alerts[p].attemptCount = max(1, alerts[p].attemptCount - 1) }
                    return [alert]
                }
            }
            return []
        }
        let primary = alerts.remove(at: i)
        indexByKey[primary.dedupeKey] = nil
        let folded = duplicates.removeValue(forKey: primary.id) ?? []
        knownIDs.remove(primary.id)
        for f in folded { knownIDs.remove(f.id) }
        if i < currentIndex { currentIndex -= 1 }
        currentIndex = min(currentIndex, max(0, alerts.count - 1))
        return [primary] + folded
    }

    /// A folded duplicate stops counting; a queued alert with duplicates hands its place to the oldest of them.
    public func withdraw(id: UUID) {
        guard let i = alerts.firstIndex(where: { $0.id == id }) else {
            if let folded = duplicates.values.joined().first(where: { $0.id == id }) { resolve(folded) }
            return
        }
        guard var rest = duplicates[id], !rest.isEmpty else { resolve(alerts[i]); return }
        var next = rest.removeFirst()
        next.attemptCount = max(1, alerts[i].attemptCount - 1)
        duplicates[id] = nil
        if !rest.isEmpty { duplicates[next.id] = rest }
        indexByKey[next.dedupeKey] = next.id
        knownIDs.remove(id)
        alerts[i] = next
    }

    @discardableResult
    public func resolveAll(where matches: (PendingAlert) -> Bool) -> [PendingAlert] {
        alerts.filter(matches).flatMap { resolve($0) }
    }

    public func showNext() { if currentIndex < alerts.count - 1 { currentIndex += 1 } }
    public func showPrevious() { if currentIndex > 0 { currentIndex -= 1 } }
}
