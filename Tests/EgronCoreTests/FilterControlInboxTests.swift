import Foundation
import Testing
@testable import EgronCore

@Suite("Filter control inbox") struct FilterControlInboxTests {
    /// Collects what the handlers were given, in order.
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String] = []
        func add(_ entry: String) { lock.withLock { entries.append(entry) } }
        var all: [String] { lock.withLock { entries } }
    }

    private func attach(_ inbox: FilterControlInbox, to log: Log) {
        inbox.attach(onConfiguration: { log.add("mode \($0.mode.rawValue)") }, onEnabled: { log.add("enabled \($0)") })
    }

    @Test func settingsSentBeforeTheFilterStartsAreAppliedWhenItAttaches() {
        let inbox = FilterControlInbox()
        let log = Log()
        inbox.receive(FilterConfiguration(mode: .alert))
        inbox.receive(enabled: true)
        #expect(log.all.isEmpty)
        attach(inbox, to: log)
        #expect(log.all == ["mode alert", "enabled true"])
    }

    @Test func onlyTheLatestEarlyValuesAreKept() {
        let inbox = FilterControlInbox()
        let log = Log()
        inbox.receive(FilterConfiguration(mode: .silentAllow))
        inbox.receive(FilterConfiguration(mode: .silentDeny))
        inbox.receive(enabled: true)
        inbox.receive(enabled: false)
        attach(inbox, to: log)
        #expect(log.all == ["mode silentDeny", "enabled false"])
    }

    @Test func valuesAfterAttachGoStraightThroughAndAreNotReplayed() {
        let inbox = FilterControlInbox()
        let log = Log()
        attach(inbox, to: log)
        #expect(log.all.isEmpty)
        inbox.receive(FilterConfiguration(mode: .silentAllow))
        inbox.receive(enabled: false)
        #expect(log.all == ["mode silentAllow", "enabled false"])
    }
}
