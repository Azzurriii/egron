import Foundation
import Observation
import EgronCore

/// The queue of connections waiting for the user's decision (Alert mode).
///
/// * Alerts are shown oldest first; `currentIndex` is the one on screen ("1 of N").
/// * An alert for the same application, server and port as a queued one is folded into it: the queued alert's
///   `attemptCount` grows and the duplicate is remembered, so one answer resolves every held connection.
/// * Resolving keeps the user on the same position in the queue (the next alert slides in), clamped to the end.
/// * The queue is bounded: beyond `capacity` distinct alerts, new ones are rejected through `onOverflow`, so the
///   backend can release the held connection with the mode's fallback instead of holding it forever.
@Observable
public final class AlertQueue: AlertQueueing {
    public private(set) var alerts: [PendingAlert] = []
    public private(set) var currentIndex: Int = 0

    @ObservationIgnored private var duplicates: [UUID: [PendingAlert]] = [:]
    @ObservationIgnored private var indexByKey: [String: UUID] = [:]
    /// Every alert id currently held, queued or folded, so a redelivered alert is spotted without scanning.
    @ObservationIgnored private var knownIDs: Set<UUID> = []
    @ObservationIgnored public let capacity: Int
    /// Called with an alert that could not be queued because the queue is full.
    @ObservationIgnored public var onOverflow: ((PendingAlert) -> Void)?

    public init(capacity: Int = 200) { self.capacity = max(1, capacity) }

    public var current: PendingAlert? { alerts.indices.contains(currentIndex) ? alerts[currentIndex] : nil }

    public func enqueue(_ alert: PendingAlert) {
        // The same alert delivered twice (for example after an IPC reconnect) is ignored.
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
            // Not a queued primary: it may be a folded duplicate, or already answered.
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

    /// The backend released this one held connection itself. A folded duplicate just stops counting; a queued alert
    /// with duplicates still waiting hands its place to the oldest of them, so they can still be answered.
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

    /// Removes every queued alert that `matches` now decides (a rule was created elsewhere, or the app quit) and
    /// returns them, duplicates included, so the backend can be told.
    @discardableResult
    public func resolveAll(where matches: (PendingAlert) -> Bool) -> [PendingAlert] {
        alerts.filter(matches).flatMap { resolve($0) }
    }

    public func showNext() { if currentIndex < alerts.count - 1 { currentIndex += 1 } }
    public func showPrevious() { if currentIndex > 0 { currentIndex -= 1 } }
}
