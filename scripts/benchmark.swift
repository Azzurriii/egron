// Run from the repository root. See docs/PERFORMANCE.md for release build instructions.
import Foundation
import EgronCore

private struct Timer {
    private let start = ContinuousClock.now
    private let cpu = clock()

    func report(_ label: String) {
        let elapsed = start.duration(to: .now).components
        let wallMS = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
        let cpuMS = Double(clock() - cpu) * 1000 / Double(CLOCKS_PER_SEC)
        print(label, String(format: "%.3f ms wall, %.3f ms CPU", wallMS, cpuMS))
    }
}

@main struct Benchmark {
    static func main() async throws {
        let catalog = try TrackerCatalog(url: URL(fileURLWithPath: "Resources/Trackers/trackers.json"))
        let domains = catalog.trackers.filter { !$0.isNeeded }.flatMap(\.domains)
        let app = AppIdentity(name: "Safari", bundleID: "com.apple.Safari",
                              path: "/Applications/Safari.app/Contents/MacOS/Safari", signing: .apple)
        let group = RuleGroup(name: "Blocked Trackers")
        let rules = domains.map {
            Rule(action: .deny, condition: RuleCondition(app: .app(app.ref()), server: .domain($0)), groupID: group.id)
        }
        let hosts = catalog.trackers.flatMap { $0.domains + $0.offListDomains }
        let requests = hosts.map { ConnectionRequest(app: app, host: $0, ip: nil, port: 443) }
        let now = Date()
        for active in [[], rules] {
            let engine = RuleEngine(rules: active, groups: [group])
            let expected = requests.filter { engine.evaluate($0, now: now).action == .deny }.count
            precondition(active.isEmpty ? expected == 0 : expected >= domains.count)
            let rounds = 20
            let timer = Timer()
            var denied = 0
            for _ in 0..<rounds {
                for request in requests where engine.evaluate(request, now: now).action == .deny { denied += 1 }
            }
            timer.report("evaluate \(active.count) rules, \(rounds * requests.count) flows, \(denied) denied")
            precondition(denied == rounds * expected)
        }

        guard let path = CommandLine.arguments.dropFirst().first else { return }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let parsing = Timer()
        let parsed = BlocklistParser.parse(String(decoding: data, as: UTF8.self))
        parsing.report("parse \(data.count) bytes, \(parsed.entries.count) entries, \(parsed.rejectedLines) rejected")
        precondition(!parsed.isOverLimit && !parsed.entries.isEmpty)
        let list = Blocklist(name: "Import", source: .imported(path: path), entries: parsed.entries)
        let building = Timer()
        let index = BlocklistIndex(lists: [list])
        building.report("build list index")
        let lookup = Timer()
        let hits = hosts.filter { index.match(host: $0, ip: nil) != nil }.count
        lookup.report("match \(hosts.count) hosts, \(hits) hits")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("bench.sqlite")
        do {
            let store = try Store(location: .file(url))
            let saving = Timer()
            try await store.save(blocklist: list)
            saving.report("save list")
            let loading = Timer()
            let snapshot = try await store.loadSnapshot()
            loading.report("load snapshot")
            precondition(snapshot.blocklists.first?.entries == list.entries.sorted { $0.value < $1.value })
        }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        print("database", size, "bytes")
    }
}
