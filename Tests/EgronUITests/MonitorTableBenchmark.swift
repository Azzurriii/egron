import Darwin
import SwiftUI
import Testing
@testable import EgronUI

/// Run alone with EGRON_MONITOR_BENCHMARK=1 swift test -c release --filter monitorTableCPU.
/// Set EGRON_MONITOR_BENCHMARK=busy for 25,000 rows and alternating batches of new flows.
/// Includes native outline updates. CPU is process time as a percentage of one core.
@MainActor @Test func monitorTableCPU() async throws {
    let mode = ProcessInfo.processInfo.environment["EGRON_MONITOR_BENCHMARK"]
    let busy = mode == "busy"
    guard busy || mode == "1" else { return }
    let count = busy ? 25_000 : 5_000
    _ = NSApplication.shared
    let model = AppModel.preview
    model.monitorExpansionSeeded = true
    model.connections = (0..<count).map {
        T.flow($0.isMultiple(of: 2) ? T.browser : T.slack, host: "h\($0).example",
               ip: "203.0.113.1", ago: Double($0) / 100)
    }
    let vm = MonitorViewModel()
    vm.start(model: model)
    let group = try #require(vm.groups.first?.id)
    let host = NSHostingView(rootView: MonitorTable(vm: vm, showInspector: .constant(false)).environment(model))
    let window = NSWindow(contentRect: NSRect(x: 20, y: 50, width: 1100, height: 640),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.ignoresMouseEvents = true
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil); vm.stop() }

    func outline(in view: NSView) -> NSOutlineView? {
        if let list = view as? NSOutlineView { return list }
        for child in view.subviews {
            if let list = outline(in: child) { return list }
        }
        return nil
    }

    func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }
    // Alternate the most recently active app, as happens when traffic arrives
    // from multiple apps. Each batch changes both group and server order.
    var added = 0
    let scenarios = busy ? ["collapsed", "expanded", "collapsed again"] : ["collapsed", "expanded", "inserting"]
    for scenario in scenarios {
        let expanded = scenario == "expanded" || scenario == "inserting"
        vm.setExpanded(group, expanded)
        try await Task.sleep(for: .seconds(2))
        let start = ProcessInfo.processInfo.systemUptime
        let cpu = cpuSeconds()
        for i in 0..<10 {
            if busy {
                let app = i.isMultiple(of: 2) ? T.slack : T.browser
                let batch = (0..<6).map {
                    T.flow(app, host: "new\(added + $0).example", ip: "203.0.113.2", ago: Double($0) / 100)
                }
                model.connections.insert(contentsOf: batch, at: 0)
                added += batch.count
            } else if scenario == "inserting" {
                model.connections.insert(T.flow(T.browser, host: "new\(i).example", ip: "203.0.113.2", ago: 0), at: 0)
                added += 1
            } else {
                model.connections[0].bytesSent += 4096
                model.connections[0].lastSeen = Date()
            }
            try await Task.sleep(for: .seconds(1))
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("Monitor CPU", scenario, (cpuSeconds() - cpu) * 100 / elapsed, "% over", elapsed, "s")
        let list = try #require(outline(in: host))
        let children = count / 2 + (busy ? added / 2 : added)
        #expect(list.numberOfRows == (expanded ? 2 + children : 2))
        #expect(vm.groups.count == 2)
        #expect(vm.groups.first?.id == group)
        #expect(vm.groups.first?.childCount == children)
        if !busy { #expect(vm.groups.first?.sent == (scenario == "collapsed" ? 40960 : 81920)) }
    }
}
