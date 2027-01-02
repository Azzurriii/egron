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

/// The once-a-second path: connections update in place, an idle second redraws nothing, and the monitor keeps its rows still while the pointer is over them.
@MainActor
@Suite("Live updates") struct LiveUpdateTests {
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

    @Test func idleGraphStopsInvalidatingAfterTrafficScrollsOut() {
        let m = AppModel.preview
        m.handle(TrafficSampleEvent(app: T.slack, at: Date(), bytesIn: 500, bytesOut: 100))
        m.secondTick(1)
        for n in 2...(MenuBarSpeedImage.historyLength + 3) { m.secondTick(n) }
        #expect(m.speedHistory == Array(repeating: RatePoint(received: 0, sent: 0), count: MenuBarSpeedImage.historyLength))
        let fired = Flag()
        withObservationTracking {
            _ = m.speedHistory
        } onChange: { fired.set() }
        for n in 34...36 { m.secondTick(n) }
        #expect(!fired.isSet)
        m.handle(TrafficSampleEvent(app: T.slack, at: Date(), bytesIn: 1, bytesOut: 0))
        for n in 37...39 { m.secondTick(n) }
        #expect(fired.isSet)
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
        m.secondTick(1)
        m.secondTick(2)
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

        let next = m.trafficRevision
        m.handle(.opened(T.flow(T.browser, host: "late.example", ip: "203.0.113.7")))
        m.secondTick(7)
        #expect(m.trafficRevision == next + 1 && m.connections.contains { $0.endpoint.host == "late.example" })
    }

    @Test func monitorClockUpdatesLabelsWithoutRebuildingUntilRowsExpire() async {
        let m = AppModel.preview
        m.monitorRange = .m5
        let flow = T.flow(T.slack, host: "chat.example", ip: "203.0.113.1")
        m.handle(.opened(flow))
        m.refreshConnections()
        m.clock = { flow.lastSeen }
        let vm = MonitorViewModel()
        vm.start(model: m)
        defer { vm.stop() }
        let changed = Flag()
        withObservationTracking {
            _ = (vm.groups, vm.rowsByID)
        } onChange: { changed.set() }

        let boundary = flow.lastSeen.addingTimeInterval(TrafficRange.m5.duration)
        m.clock = { boundary }
        vm.updateTime()
        await Task.yield()
        #expect(vm.now == boundary && !changed.isSet)
        #expect(vm.rowsByID[flow.id] != nil)

        m.clock = { boundary.addingTimeInterval(1) }
        vm.updateTime()
        for _ in 0..<100 where !changed.isSet { await Task.yield() }
        #expect(changed.isSet && vm.groups.isEmpty && vm.rowsByID.isEmpty)
        #expect(vm.emptyReason == .outOfRange(.m5))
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

        // Pointer over the list: a new server and a new app appear; nothing shown moves, new rows go to the end.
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
        #expect(vm.rowsByID[a]?.received == 7 && vm.rowsByID[b]?.received == 0)

        vm.sortOrder = [KeyPathComparator(\MonitorRow.title)]
        vm.refresh()
        #expect(vm.groups.map(\.title) == ["Browser", "Finder", "Slack"])
        vm.sortOrder = [KeyPathComparator(\MonitorRow.lastSeen, order: .reverse)]
        vm.refresh()

        // From the list to the inspector: the hold is never dropped on the way.
        vm.holdReleaseDelay = .milliseconds(20)
        vm.pointer(false, over: .list)
        #expect(vm.holdsRowOrder)
        vm.pointer(true, over: .inspector)
        try await Task.sleep(for: .milliseconds(150))
        #expect(vm.holdsRowOrder)
        m.handle(.traffic(id: site, bytesSent: 1, bytesReceived: 1, at: now.addingTimeInterval(10)))
        m.refreshConnections()
        vm.refresh()
        #expect(vm.groups.map(\.title) == ["Finder", "Slack", "Browser"])

        vm.pointer(false, over: .inspector)
        #expect(vm.holdsRowOrder)
        for _ in 0..<200 where vm.holdsRowOrder { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!vm.holdsRowOrder)
        vm.refresh()
        #expect(vm.groups.map(\.title) == ["Browser", "Finder", "Slack"])
        #expect(vm.groups[2].servers.map(\.title) == ["c.chat.example", "a.chat.example", "b.chat.example"])
    }

    @Test func ruleIndexAndRowsFollowEditsAndPendingDeletes() async throws {
        let m = AppModel.preview
        let first = try #require(m.addRule(Rule(action: .deny, condition: RuleCondition(server: .host("first.example")), groupID: m.groups[0].id)))
        let second = try #require(m.addRule(Rule(action: .deny, condition: RuleCondition(server: .host("second.example")), groupID: m.groups[0].id)))
        let original = m.ruleRows(suggestions: [:])
        let now = Date()
        m.pendingRuleMatches[first.id] = (2, now)
        m.applyMatchCounts()
        #expect(original.first?.matchCount == 2)
        #expect(m.deleteRule(first.id))
        m.pendingRuleMatches = [first.id: (9, now), second.id: (3, now)]
        await m.flushPersistence()
        let saved = try await m.store.loadSnapshot().rules
        #expect(saved.count == 1 && saved.first?.id == second.id && saved.first?.matchCount == 3)
        m.groups[0].name = "Renamed"
        let rows = m.ruleRows(suggestions: [second.id: .unused])
        #expect(rows.count == 1 && rows.first?.groupName == "Renamed" && rows.first?.suggestion == .unused)
        #expect(m.ruleRows(suggestions: [:]).first?.suggestion == nil)
    }

    @Test func mergingRulesAppendsInEachGroupAndRefreshesTheIndex() async throws {
        let m = AppModel.preview
        let group = m.groups[0]
        let existing = try #require(m.addRule(Rule(action: .deny, condition: RuleCondition(server: .host("original.example")), groupID: group.id)))
        m.pendingRuleMatches[existing.id] = (1, Date())
        m.applyMatchCounts()
        let imported = RuleGroup(name: group.name)
        let extra = RuleGroup(name: "Additional")
        let rules = [imported, extra, imported].enumerated().map { i, g in
            Rule(action: .deny, condition: RuleCondition(server: .host("import\(i).example")), groupID: g.id)
        }
        let data = try RulesArchive(groups: [imported, extra], rules: rules).encoded()
        let summary = try m.importRules(from: data, mode: .merge)
        #expect(summary.addedRules == 3)
        #expect(m.rules(in: group).map(\.id) == [existing.id, rules[0].id, rules[2].id])
        #expect(m.rules(in: extra).map(\.sortOrder) == [0])
        m.pendingRuleMatches[rules[2].id] = (7, Date())
        await m.flushPersistence()
        let saved = try await m.store.loadSnapshot().rules
        let last = try #require(saved.first { $0.id == rules[2].id })
        #expect(last.matchCount == 7 && last.sortOrder == 2 && last.groupID == group.id)
    }

    @Test func monitorOnlyInvalidatesOutlineWhenRowIDsOrOrderChange() throws {
        let m = T.model()
        let vm = MonitorViewModel()
        vm.start(model: m)
        defer { vm.stop() }
        let id = m.connections[0].id
        let outline = Flag(), values = Flag()
        withObservationTracking {
            _ = (vm.tableGroups, vm.emptyReason)
        } onChange: { outline.set() }
        withObservationTracking {
            _ = vm.rowsByID[id]
        } onChange: { values.set() }

        m.connections[0].bytesSent += 100
        vm.refresh()
        #expect(values.isSet && !outline.isSet)
        #expect(vm.rowsByID[id]?.sent == m.connections[0].bytesSent)

        // Swap two flows within one app while keeping both group IDs in order.
        let before = try #require(vm.tableGroups.first)
        m.connections[1].lastSeen = m.connections[0].lastSeen.addingTimeInterval(1)
        m.connections.swapAt(0, 1)
        vm.refresh()
        #expect(outline.isSet)
        #expect(vm.tableGroups.first?.id == before.id)
        #expect(vm.tableGroups.first?.servers.first?.id == m.connections[0].id)

        let removed = Flag()
        withObservationTracking {
            _ = vm.tableGroups
        } onChange: { removed.set() }
        m.connections.removeFirst()
        vm.refresh()
        #expect(removed.isSet)
    }

    @Test func collapsedGroupKeepsItsCurrentChildrenWithoutInvalidatingTheOutline() throws {
        let m = T.model()
        let vm = MonitorViewModel()
        vm.start(model: m)
        defer { vm.stop() }
        let group = try #require(vm.groups.first)
        vm.setExpanded(group.id, false)
        let outline = Flag()
        withObservationTracking {
            _ = vm.tableGroups
        } onChange: { outline.set() }

        let incoming = T.flow(try #require(group.app), host: "new.example", ip: "203.0.113.5", ago: 0)
        m.connections.insert(incoming, at: 0)
        vm.refresh()
        #expect(!outline.isSet)
        #expect(vm.rowsByID[group.id]?.childCount == group.childCount + 1)
        #expect(vm.rowsByID[incoming.id]?.connection == incoming)
        vm.setExpanded(group.id, true)
        #expect(vm.tableGroups.first?.servers.first?.id == incoming.id)

        m.connections.removeFirst()
        vm.refresh()
        #expect(outline.isSet)
        #expect(vm.rowsByID[incoming.id] == nil)
    }

    @Test func monitorReusesOnlyExactMatchesAcrossChanges() throws {
        let m = T.model()
        let vm = MonitorViewModel()
        vm.start(model: m)
        defer { vm.stop() }
        let id = m.connections[0].id
        for grouping in [ConnectionGrouping.apps, .domains, .countries, .apps] {
            m.monitorGrouping = grouping
            vm.refresh()
            m.connections[0].bytesReceived += 7
            m.connections[0].endpoint.geo?.countryCode = "CA"
            m.connections[0].endpoint.geo?.city = "Toronto"
            m.connections[0].verdict = Verdict(action: .deny, source: .modeDefault(.alert), reason: "changed")
            vm.refresh()
            let fresh = MonitorViewModel()
            fresh.start(model: m)
            defer { fresh.stop() }
            #expect(vm.groups.map(\.id) == fresh.groups.map(\.id))
            for group in fresh.groups {
                let reused = try #require(vm.rowsByID[group.id])
                #expect(reused.received == group.received && reused.location == group.location && reused.verdict == group.verdict)
                #expect(reused.servers.map(\.connection) == group.servers.map(\.connection))
            }
            let row = try #require(vm.rowsByID[id])
            #expect(row.grouping == grouping && row.connection == m.connections[0])
        }
        m.connections.removeFirst()
        vm.refresh()
        #expect(vm.rowsByID[id] == nil)
    }

    @Test func matchingOneRuleOnlyInvalidatesItsStats() throws {
        let m = AppModel.preview
        let rule = try #require(m.addRule(Rule(action: .deny, condition: RuleCondition(app: .app(T.slack.ref())), groupID: m.groups[0].id)))
        let other = try #require(m.duplicateRule(rule.id))
        let list = Flag(), matched = Flag(), untouched = Flag()
        let rows = withObservationTracking {
            m.ruleRows(suggestions: m.suggestionKinds)
        } onChange: { list.set() }
        let row = try #require(rows.first { $0.id == rule.id })
        let second = try #require(rows.first { $0.id == other.id })
        _ = withObservationTracking { row.matchCount } onChange: { matched.set() }
        _ = withObservationTracking { second.matchCount } onChange: { untouched.set() }
        let at = Date()
        m.pendingRuleMatches[rule.id] = (4, at)
        m.applyMatchCounts()
        #expect(matched.isSet && !untouched.isSet && !list.isSet)
        #expect(row.matchCount == 4 && row.lastMatchedSort == at)
        #expect(rows.sorted { $0.matchCount > $1.matchCount }.first?.id == rule.id)

        var edited = row.rule
        edited.name = "Updated"
        m.updateRule(edited)
        #expect(list.isSet)
        #expect(m.rule(id: rule.id)?.matchCount == 4)
        m.clearHistory()
        #expect(m.ruleRows(suggestions: [:]).allSatisfy { $0.matchCount == 0 && $0.stats.lastMatch == nil })
    }

    @Test func tidyUpRechecksUsageAndExpiryWithoutEditingRules() {
        let m = AppModel.preview
        let start = Date()
        let group = m.groups[0].id
        let broad = Rule(action: .allow, condition: RuleCondition(), lifetime: .until(start.addingTimeInterval(60)), groupID: group)
        let narrow = Rule(action: .allow, condition: RuleCondition(server: .host("chat.example")),
                          lastMatchedAt: start.addingTimeInterval(-90 * 86400 + 10), matchCount: 1, lifetime: broad.lifetime, groupID: group)
        m.rules = [broad, narrow]
        m.clock = { start }
        #expect(m.suggestion(for: narrow) == .redundant)
        m.clock = { start.addingTimeInterval(31) }
        #expect(m.suggestion(for: narrow) == .unused)
        m.pendingRuleMatches[narrow.id] = (1, m.clock())
        m.applyMatchCounts()
        #expect(m.suggestion(for: narrow) == .redundant)
        m.clock = { start.addingTimeInterval(60) }
        #expect(m.suggestion(for: narrow) == nil)
    }

    @Test func matchCountersAreWrittenOncePerTickAndAreNotARuleEdit() throws {
        let m = AppModel.preview
        let rule = try #require(m.addRule(Rule(action: .deny, condition: RuleCondition(app: .app(T.slack.ref())), groupID: m.groups[0].id)))
        let revision = m.analysisRevision
        let at = Date()
        for i in 0..<3 {
            var c = T.flow(T.slack, host: "h\(i).chat.example", ip: "203.0.113.\(i + 1)", action: .deny, count: 2)
            c.verdict = Verdict(action: .deny, source: .rule(rule.id), reason: "test")
            c.lastSeen = at.addingTimeInterval(Double(i))
            m.handle(.opened(c))
        }
        #expect(m.rule(id: rule.id)?.matchCount == 0)
        m.secondTick(1)
        #expect(m.rule(id: rule.id)?.matchCount == 6)
        #expect(m.rule(id: rule.id)?.lastMatchedAt == at.addingTimeInterval(2))
        #expect(m.dirtyRuleIDs.contains(rule.id))
        #expect(m.analysisRevision == revision)
    }

    @Test func defaultMonitorOrderPreservesTiesInsideASelectedRange() throws {
        let m = AppModel.preview
        let at = Date()
        for host in ["z.chat.example", "a.chat.example", "b.chat.example"] {
            var flow = T.flow(T.slack, host: host, ip: "203.0.113.1")
            flow.lastSeen = host == "b.chat.example" ? at.addingTimeInterval(1) : at
            m.handle(.opened(flow))
        }
        m.refreshConnections()
        m.timeSelection = at...at.addingTimeInterval(2)
        let vm = MonitorViewModel()
        vm.start(model: m)
        defer { vm.stop() }
        let group = try #require(vm.groups.first)
        #expect(group.servers.map(\.title) == ["b.chat.example", "a.chat.example", "z.chat.example"])
        #expect(group.lastSeen == at.addingTimeInterval(1))
    }

    @Test func monitorSortsEachColumnAndSettlesEqualValuesById() {
        let m = AppModel.preview
        m.handle(.opened(T.flow(T.slack, host: "b.chat.example", ip: "203.0.113.2", sent: 5, ago: 30)))
        m.handle(.opened(T.flow(T.slack, host: "a10.chat.example", ip: "203.0.113.1", sent: 5, ago: 20)))
        m.handle(.opened(T.flow(T.slack, host: "a9.chat.example", ip: "203.0.113.3", sent: 9, ago: 10)))
        m.refreshConnections()
        let vm = MonitorViewModel()
        vm.start(model: m)
        defer { vm.stop() }
        func servers() -> [String] { vm.groups[0].servers.map(\.title) }
        #expect(servers() == ["a9.chat.example", "a10.chat.example", "b.chat.example"])
        vm.sortOrder = [KeyPathComparator(\MonitorRow.sent, order: .reverse)]
        vm.refresh()
        #expect(servers() == ["a9.chat.example", "a10.chat.example", "b.chat.example"])
        vm.sortOrder = [KeyPathComparator(\MonitorRow.sent)]
        vm.refresh()
        #expect(servers() == ["a10.chat.example", "b.chat.example", "a9.chat.example"])
        // Names sort as the Finder sorts them: 9 before 10.
        vm.sortOrder = [KeyPathComparator(\MonitorRow.title)]
        vm.refresh()
        #expect(servers() == ["a9.chat.example", "a10.chat.example", "b.chat.example"])
        vm.sortOrder = [KeyPathComparator(\MonitorRow.title, order: .reverse)]
        vm.refresh()
        #expect(servers() == ["b.chat.example", "a10.chat.example", "a9.chat.example"])
    }

    @Test func serverRowsCarryTheirInterfaceAndSortByIt() {
        let m = AppModel.preview
        m.handle(.opened(T.flow(T.slack, host: "a.chat.example", ip: "203.0.113.1", ago: 30)))
        m.handle(.opened(T.flow(T.slack, host: "b.chat.example", ip: "203.0.113.2",
                                interface: NetworkInterface(name: "utun3", kind: .vpn), ago: 20)))
        m.refreshConnections()
        let vm = MonitorViewModel()
        vm.start(model: m)
        defer { vm.stop() }
        let servers = vm.groups[0].servers
        #expect(servers.first { $0.title == "a.chat.example" }?.interface == "Wi-Fi (en0)")
        #expect(servers.first { $0.title == "b.chat.example" }?.interface == "VPN (utun3)")
        #expect(vm.groups[0].interface == "Multiple")
        vm.sortOrder = [KeyPathComparator(\MonitorRow.interface, order: .reverse)]
        vm.refresh()
        #expect(vm.groups[0].servers.map(\.title) == ["a.chat.example", "b.chat.example"])
        vm.stopSorting(by: \MonitorRow.interface)
        #expect(vm.sortOrder == MonitorViewModel.defaultSortOrder)
        vm.refresh()
        #expect(vm.groups[0].servers.map(\.title) == ["b.chat.example", "a.chat.example"])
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
        queue.enqueue(PendingAlert(app: T.slack, endpoint: endpoint))
        queue.enqueue(PendingAlert(app: T.slack, endpoint: endpoint, direction: .incoming))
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
        #expect(queue.resolve(second).map(\.id) == [second.id])
        m.handle(.alertWithdrawn(id: other.id))
        m.handle(.alertWithdrawn(id: UUID()))
        #expect(m.pendingAlerts.isEmpty)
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

    @Test func aClosedAlertPanelReturnsOnlyForANewAlert() {
        let a = UUID(), b = UUID(), c = UUID()
        #expect(AlertPanelController.reopens(waiting: [a], closed: []))
        // The alerts the user closed it on, or what is left of them after some time out, keep it closed.
        #expect(!AlertPanelController.reopens(waiting: [a, b], closed: [a, b]))
        #expect(!AlertPanelController.reopens(waiting: [b], closed: [a, b]))
        #expect(AlertPanelController.reopens(waiting: [a, b, c], closed: [a, b]))
    }

    @Test func theAlertIsCentredInTheUpperPartOfTheScreen() {
        let visible = NSRect(x: 100, y: 50, width: 1600, height: 1000)
        let size = NSSize(width: 464, height: 520)
        let p = AlertPanelController.alertTopLeft(size: size, in: visible)
        #expect(p.x + size.width / 2 == visible.midX)
        #expect(p.y == visible.maxY - 144)                       // three tenths of the 480 free points above
        #expect(p.y - size.height > visible.minY)
        #expect(AlertPanelController.alertTopLeft(size: NSSize(width: 464, height: 1200), in: visible).y == visible.maxY)
    }
}
