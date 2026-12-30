import Darwin
import SwiftUI
import Testing
@testable import EgronUI

/// Run alone with EGRON_MONITOR_BENCHMARK=1 swift test -c release --filter monitorTableCPU.
/// Includes native outline updates. CPU is process time as a percentage of one core.
@MainActor @Test func monitorTableCPU() async throws {
    guard ProcessInfo.processInfo.environment["EGRON_MONITOR_BENCHMARK"] == "1" else { return }
    _ = NSApplication.shared
    let model = AppModel.preview
    model.monitorExpansionSeeded = true
    model.connections = (0..<5000).map {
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
    for scenario in ["collapsed", "expanded", "inserting"] {
        vm.setExpanded(group, scenario != "collapsed")
        try await Task.sleep(for: .seconds(2))
        let start = ProcessInfo.processInfo.systemUptime
        let cpu = cpuSeconds()
        for i in 0..<10 {
            if scenario == "inserting" {
                model.connections.insert(T.flow(T.browser, host: "new\(i).example", ip: "203.0.113.2", ago: 0), at: 0)
            } else {
                model.connections[0].bytesSent += 4096
                model.connections[0].lastSeen = Date()
            }
            try await Task.sleep(for: .seconds(1))
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("Monitor CPU", scenario, (cpuSeconds() - cpu) * 100 / elapsed, "% over", elapsed, "s")
        let list = try #require(outline(in: host))
        #expect(list.numberOfRows == (scenario == "collapsed" ? 2 : scenario == "expanded" ? 2502 : 2512))
        #expect(vm.groups.count == 2)
        #expect(vm.groups.first?.childCount == (scenario == "inserting" ? 2510 : 2500))
        #expect(vm.groups.first?.sent == (scenario == "collapsed" ? 40960 : 81920))
    }
}
