import Foundation
import Testing
import EgronCore
@testable import EgronUI

/// EGRON_BENCHMARK=1 swift test -c release --filter hotPathCheck
/// Median time per operation across five batches after warmup. No machine-specific thresholds.
@MainActor @Test func hotPathCheck() {
    guard ProcessInfo.processInfo.environment["EGRON_BENCHMARK"] == "1" else { return }

    func bench(_ name: String, _ n: Int, _ body: (Int) -> Int) {
        var sum = body(0)
        var samples = [Double]()
        for _ in 0..<5 {
            let start = DispatchTime.now().uptimeNanoseconds
            for i in 1...n { sum &+= body(i) }
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / Double(n) / 1000)
        }
        print("BENCH", name, samples.sorted()[2], "us", "checksum", sum)
    }
    let m = AppModel.preview
    let group = m.groups[0].id
    let rules = (0..<1200).map { Rule(action: .deny, condition: RuleCondition(server: .host("h\($0).example")), groupID: group) }
    m.rules = rules
    let now = Date()
    bench("3 matches", 500) { i in
        for j in 0..<3 { m.pendingRuleMatches[rules[(i + j) % rules.count].id] = (1, now) }
        m.applyMatchCounts()
        return m.dirtyRuleIDs.count
    }
    bench("cached rows", 30) { _ in m.ruleRows(suggestions: [:]).count }
    bench("analysis", 1) { _ in RuleAnalyzer.redundantRuleIDs(in: rules, now: now).count }
    m.connections = (0..<5000).map {
        T.flow(T.browser, host: "h\($0).site\($0 % 100).example", ip: "203.0.113.1", ago: Double($0) / 100)
    }
    m.monitorGrouping = .domains
    let vm = MonitorViewModel()
    vm.start(model: m)
    bench("monitor domains", 10) { _ in
        m.connections[0].bytesSent += 1
        vm.refresh()
        return vm.groups.count
    }
    m.monitorGrouping = .apps
    bench("monitor one app", 10) { _ in
        m.connections[0].bytesSent += 1
        vm.refresh()
        return vm.groups.count
    }
    for text in ["missing", "host:site1.example", "app:Browser", "site1"] {
        m.searchText = text
        bench("monitor search \(text)", 5) { _ in
            vm.refresh()
            return vm.groups.reduce(0) { $0 + $1.childCount }
        }
    }
    bench("host suggestions", 10) { _ in m.searchCompletions(for: "host:h").count }
    vm.stop()
}
