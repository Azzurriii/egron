import Darwin
import Testing
@testable import EgronCore

@Suite("Interface counters") struct InterfaceCountersTests {
    typealias S = InterfaceCounters.Sample

    @Test func firstSnapshotHasNoRateThenDeltasAreSummed() {
        var meter = InterfaceRateMeter()
        #expect(meter.bytesSinceLast([1: S(received: 100, sent: 50)]) == nil)
        let moved = meter.bytesSinceLast([1: S(received: 400, sent: 80), 2: S(received: 9_000, sent: 9_000)])
        #expect(moved == S(received: 300, sent: 30))
        #expect(meter.bytesSinceLast([1: S(received: 500, sent: 90), 2: S(received: 9_100, sent: 9_050)]) == S(received: 200, sent: 60))
    }

    @Test func resetOrRemovedInterfacesAddNothing() {
        var meter = InterfaceRateMeter()
        _ = meter.bytesSinceLast([1: S(received: 1_000, sent: 1_000), 2: S(received: 10, sent: 10)])
        #expect(meter.bytesSinceLast([1: S(received: 5, sent: 2_000)]) == S(received: 0, sent: 1_000))
    }

    @Test func readsThisMacWithoutLoopback() throws {
        let snapshot = try #require(InterfaceCounters.read())
        let loopback = if_nametoindex("lo0")
        #expect(loopback == 0 || snapshot[loopback] == nil)
    }
}
