import Foundation
import AppKit
import Observation
import Testing
import EgronCore
@testable import EgronUI

/// Set from an observation callback, which may run on any thread.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// The once-a-second path: the connection list is updated in place, an idle second redraws nothing, and the
/// monitor keeps its rows where they are while the pointer is over them.
@MainActor
@Suite("Live updates") struct LiveUpdateTests {
    /// Deterministic pseudo-random numbers, so a failure can be reproduced.
    struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }

    private func isOrdered(_ list: [Connection]) -> Bool {
        zip(list, list.dropFirst()).allSatisfy { AppModel.listedBefore($0, $1) }
    }

    @Test func theListUpdatedInPlaceEqualsAFullSort() {
        let m = AppModel.preview
        var random = Generator(state: 42)
        let base = Date().addingTimeInterval(-10_000)
        var ids: [String] = []
        for step in 0..<400 {
            // A few events, then a refresh, the way a second of traffic arrives. Times go backwards now and then.
            for _ in 0..<Int.random(in: 1...6, using: &random) {
                let at = base.addingTimeInterval(Double(step * 10 + Int.random(in: -200...9, using: &random)))
                switch Int.random(in: 0..<4, using: &random) {
                case 0, 1:
                    var c = T.flow(Bool.random(using: &random) ? T.slack : T.browser, host: "h\(Int.random(in: 0..<120, using: &random)).example", ip: "203.0.113.9")
                    c.firstSeen = at; c.lastSeen = at
                    ids.append(c.id)
                    m.handle(.opened(c))
                case 2:
                    if let id = ids.randomElement(using: &random) { m.handle(.traffic(id: id, bytesSent: 10, bytesReceived: 20, at: at)) }
                default:
                    if let id = ids.randomElement(using: &random) { m.handle(.closed(id: id, at: at)) }
                }
            }
            m.refreshConnections()
            #expect(m.flowChanges.isEmpty)
            let expected = m.flows.values.sorted(by: AppModel.listedBefore)
            #expect(m.connections == expected, "step \(step)")
            if m.connections != expected { return }
        }
        #expect(m.connections.count > 100 && isOrdered(m.connections))
    }

    @Test func aVerdictChangeKeepsTheFlowInPlace() {
        let m = T.model()
        let before = m.connections.map(\.id)
        let id = before[2]
        m.flows[id]?.verdict = Verdict(action: .deny, source: .modeDefault(.alert), reason: "changed")
        m.flowChanged(id, listedAt: m.flows[id]!.lastSeen)
        m.refreshConnections()
        #expect(m.connections.map(\.id) == before && m.connections[2].isDenied)
    }

    @Test func rangeQueriesReadTheHeadOfTheList() {
        let m = AppModel.preview
        for (i, ago) in [5.0, 400, 4000, 90_000].enumerated() {
            m.handle(.opened(T.flow(T.slack, host: "h\(i).example", ip: "203.0.113.\(i)", ago: ago)))
        }
        m.refreshConnections()
        #expect(m.connectionsInRange(.m5).count == 1 && m.connectionsInRange(.h1).count == 2 && m.connectionsInRange(.h24).count == 3)
        #expect(m.connectionsSince(.distantPast).count == 4 && m.connectionsSince(Date()).isEmpty)
        #expect(m.connectionCount == m.connectionsInRange(m.monitorRange).count)
    }

    @Test func housekeepingDropsTheFlowsPastRetention() {
        let m = AppModel.preview
        m.updateSettings { $0.historyRetentionDays = 1 }
        m.handle(.opened(T.flow(T.slack, host: "new.example", ip: "203.0.113.1", ago: 60)))
        m.handle(.opened(T.flow(T.slack, host: "old.example", ip: "203.0.113.2", ago: 3 * 86_400)))
        m.handle(.opened(T.flow(T.browser, host: "older.example", ip: "203.0.113.3", ago: 9 * 86_400)))
        m.housekeeping(Date())
        #expect(m.connections.map(\.endpoint.host) == ["new.example"] && m.flows.count == 1)
    }

    @Test func anIdleSecondChangesNothingObserved() {
        let m = T.model()
        let start = Date(timeIntervalSince1970: 1_800_000_003)   // three seconds into a 10-second bucket
        m.clock = { start }
        m.handle(TrafficSampleEvent(app: T.slack, at: Date(), bytesIn: 500, bytesOut: 100))
        m.secondTick(1)   // publishes the sample
        m.secondTick(2)   // the rates fall back to zero
        #expect(m.liveInRate == 0 && m.appRates.isEmpty)

        let revision = m.trafficRevision
        let report = m.trafficReport(range: .h24)
        let fired = Flag()
        withObservationTracking {
            _ = (m.liveInRate, m.liveOutRate, m.appRates, m.trafficRevision, m.connections, m.blocklists, m.rules)
        } onChange: { fired.set() }
        m.clock = { start.addingTimeInterval(1) }
        m.secondTick(3)
        m.clock = { start.addingTimeInterval(2) }
        m.secondTick(4)
        #expect(!fired.isSet && m.trafficRevision == revision)
        #expect(m.trafficReport(range: .h24) == report)

        // The charts' windows slide with the clock: a new 10-second bucket is a change even without traffic.
        m.clock = { start.addingTimeInterval(8) }
        m.secondTick(6)
        #expect(fired.isSet && m.trafficRevision == revision + 1)

        // And so is a flow.
        let next = m.trafficRevision
        m.handle(.opened(T.flow(T.browser, host: "late.example", ip: "203.0.113.7")))
        m.secondTick(7)
        #expect(m.trafficRevision == next + 1 && m.connections.contains { $0.endpoint.host == "late.example" })
    }

    @Test func monitorRowsKeepTheirPlaceWhileHeld() async throws {
        let m = AppModel.preview
        let now = Date()
        func open(_ app: AppIdentity, _ host: String, ago: TimeInterval) -> String {
            let c = T.flow(app, host: host, ip: "203.0.113.1", ago: ago)
            m.handle(.opened(c))
            return c.id
        }
        let a = open(T.slack, "a.chat.example", ago: 30)
        let b = open(T.slack, "b.chat.example", ago: 20)
        let site = open(T.browser, "www.site.example", ago: 10)
        m.refreshConnections()

        let vm = MonitorViewModel()
        vm.start(model: m)
        defer { vm.stop() }
        #expect(vm.groups.map(\.title) == ["Browser", "Slack"])
        #expect(vm.groups[1].servers.map(\.title) == ["b.chat.example", "a.chat.example"])

        // Pointer over the list: Slack becomes the most recent app and `a` its most recent server, a new server
        // and a new app appear. Nothing that was shown moves; the new rows go to the end.
        vm.pointer(true, over: .list)
        #expect(vm.holdsRowOrder)
        vm.refresh()
        m.handle(.traffic(id: a, bytesSent: 5, bytesReceived: 7, at: now))
        m.handle(.opened(T.flow(T.slack, host: "c.chat.example", ip: "203.0.113.5", ago: -1)))
        let finder = AppIdentity(name: "Finder", bundleID: "com.example.finder", path: "/System/Finder", signing: .apple)
        m.handle(.opened(T.flow(finder, host: "files.example", ip: "203.0.113.6", ago: -2)))
        m.refreshConnections()
        vm.refresh()
        #expect(vm.groups.map(\.title) == ["Browser", "Slack", "Finder"])
        #expect(vm.groups[1].servers.map(\.title) == ["b.chat.example", "a.chat.example", "c.chat.example"])
        // The values are live all the same.
        #expect(vm.rowsByID[a]?.received == 7 && vm.rowsByID[b]?.received == 0)

        // Changing the sort order sorts at once, even while held.
        vm.sortOrder = [KeyPathComparator(\MonitorRow.title)]
        vm.refresh()
        #expect(vm.groups.map(\.title) == ["Browser", "Finder", "Slack"])
        vm.sortOrder = [KeyPathComparator(\MonitorRow.lastSeen, order: .reverse)]
        vm.refresh()

        // From the list to the inspector (to act on a row): the hold is never dropped on the way, however long
        // the pointer then stays there.
        vm.holdReleaseDelay = .milliseconds(20)
        vm.pointer(false, over: .list)
        #expect(vm.holdsRowOrder)
        vm.pointer(true, over: .inspector)
        try await Task.sleep(for: .milliseconds(150))
        #expect(vm.holdsRowOrder)
        m.handle(.traffic(id: site, bytesSent: 1, bytesReceived: 1, at: now.addingTimeInterval(10)))   // Browser is now the most recent
        m.refreshConnections()
        vm.refresh()
        #expect(vm.groups.map(\.title) == ["Finder", "Slack", "Browser"])

        // Pointer gone from both: after the short delay the rows are sorted by activity again.
        vm.pointer(false, over: .inspector)
        #expect(vm.holdsRowOrder)
        for _ in 0..<200 where vm.holdsRowOrder { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!vm.holdsRowOrder)
        vm.refresh()
        #expect(vm.groups.map(\.title) == ["Browser", "Finder", "Slack"])
        #expect(vm.groups[2].servers.map(\.title) == ["c.chat.example", "a.chat.example", "b.chat.example"])
    }

    @Test func hidingTheInspectorLetsGoOfTheRows() async throws {
        let vm = MonitorViewModel()
        vm.holdReleaseDelay = .milliseconds(10)
        vm.pointer(true, over: .inspector)
        #expect(vm.holdsRowOrder)
        vm.pointer(false, over: .inspector)   // what the screen reports when the inspector is hidden
        for _ in 0..<200 where vm.holdsRowOrder { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!vm.holdsRowOrder)
    }

    @Test func alertsFoldOnlyWhenOneAnswerFitsThemAll() {
        let queue = AlertQueue()
        let endpoint = Endpoint(host: "peer.example", ip: "203.0.113.1", port: 8080, transport: .tcp)
        let out = PendingAlert(app: T.slack, endpoint: endpoint)
        queue.enqueue(out)
        queue.enqueue(PendingAlert(app: T.slack, endpoint: endpoint))                          // same question
        queue.enqueue(PendingAlert(app: T.slack, endpoint: endpoint, direction: .incoming))    // a different one
        queue.enqueue(PendingAlert(app: T.slack, endpoint: Endpoint(host: "peer.example", ip: "203.0.113.1", port: 8080, transport: .udp)))
        #expect(queue.alerts.count == 3 && queue.alerts[0].attemptCount == 2)
        #expect(queue.resolve(out).count == 2 && queue.alerts.map(\.direction) == [.incoming, .outgoing])
    }

    @Test func aWithdrawnAlertLeavesTheQueueAndItsDuplicatesStay() {
        let queue = AlertQueue()
        let m = AppModel(store: try! Store(location: .memory), alertQueue: queue)
        let endpoint = Endpoint(host: "a.chat.example", ip: "203.0.113.1", port: 443, transport: .tcp)
        let first = PendingAlert(app: T.slack, endpoint: endpoint), second = PendingAlert(app: T.slack, endpoint: endpoint)
        let other = PendingAlert(app: T.browser, endpoint: endpoint)
        for a in [first, second, other] { m.enqueueAlert(a) }
        #expect(m.pendingAlerts.map(\.id) == [first.id, other.id] && m.pendingAlerts[0].attemptCount == 2)

        // The first connection timed out in the filter: the second one, still held, takes its place.
        m.handle(.alertWithdrawn(id: first.id))
        #expect(m.pendingAlerts.map(\.id) == [second.id, other.id] && m.pendingAlerts[0].attemptCount == 1)
        // Answering it releases exactly that connection.
        #expect(queue.resolve(second).map(\.id) == [second.id])
        m.handle(.alertWithdrawn(id: other.id))
        m.handle(.alertWithdrawn(id: UUID()))   // already answered: nothing to do
        #expect(m.pendingAlerts.isEmpty)
        // A withdrawn alert can be asked again later.
        m.enqueueAlert(first)
        #expect(m.pendingAlerts.count == 1)
    }

    @Test func storedFlowsAreNotLiveAfterARestart() async throws {
        let store = try Store(location: .memory)
        var open = T.flow(T.slack, host: "wss.chat.example", ip: "203.0.113.1")
        open.isLive = true; open.state = .established
        let denied = T.flow(T.browser, host: "ads.example", ip: "203.0.113.2", action: .deny)
        try await store.save(connections: [open, denied])
        let m = AppModel(store: store)
        await m.load()
        #expect(m.connections.count == 2 && !m.connections.contains { $0.isLive })
        #expect(m.connection(id: open.id)?.state == .closed && m.connection(id: denied.id)?.state == .blocked)
    }

    @Test func theAlertTakesTheKeyboardOnlyFromEgronItself() {
        #expect(AlertPanelController.takesKeyboard(appIsActive: true, typingInOwnTextField: false))
        #expect(!AlertPanelController.takesKeyboard(appIsActive: true, typingInOwnTextField: true))
        // Another app is in front: whatever is typed there, Return included, stays there.
        #expect(!AlertPanelController.takesKeyboard(appIsActive: false, typingInOwnTextField: false))
    }

    @Test func theAlertIsCentredInTheUpperPartOfTheScreen() {
        let visible = NSRect(x: 100, y: 50, width: 1600, height: 1000)
        let size = NSSize(width: 464, height: 520)
        let p = AlertPanelController.alertTopLeft(size: size, in: visible)
        #expect(p.x + size.width / 2 == visible.midX)
        #expect(p.y == visible.maxY - 144)                       // three tenths of the 480 free points above
        #expect(p.y - size.height > visible.minY)                // room below to grow
        // Taller than the screen: flush with the top.
        #expect(AlertPanelController.alertTopLeft(size: NSSize(width: 464, height: 1200), in: visible).y == visible.maxY)
    }
}
