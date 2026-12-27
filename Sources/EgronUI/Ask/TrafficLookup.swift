#if EGRON_ASK_DEV
import SwiftUI
import FoundationModels
import EgronCore

/// The same bucket selection drives the answer and the source table. No per-host byte estimates.
struct TrafficLookup: Identifiable {
    let id = UUID()
    let interval: ClosedRange<Date>
    let appID: String?
    let uploadsFirst: Bool
    let buckets: TrafficRange

    var title: String { Self.label(interval) }

    static func label(_ span: ClosedRange<Date>) -> String {
        span.lowerBound.formatted(date: .abbreviated, time: .shortened) + " to " + span.upperBound.formatted(date: .abbreviated, time: .shortened)
    }

    func rows(_ ledger: TrafficLedger) -> [AppTraffic] {
        ledger.apps.values.compactMap { app -> AppTraffic? in
            guard appID == nil || appID == app.id else { return nil }
            let samples = ledger.series(buckets, appID: app.id, now: interval.upperBound)
                .filter { interval.contains($0.bucketStart) }
            guard samples.contains(where: { $0.connections > 0 || $0.bytesIn > 0 || $0.bytesOut > 0 }) else { return nil }
            return AppTraffic(app: app, bytesIn: samples.reduce(0) { $0 &+ $1.bytesIn },
                              bytesOut: samples.reduce(0) { $0 &+ $1.bytesOut })
        }.sorted {
            let a = uploadsFirst ? $0.bytesOut : $0.bytesIn
            let b = uploadsFirst ? $1.bytesOut : $1.bytesIn
            return a != b ? a > b : $0.id < $1.id
        }
    }
}

struct TrafficLookupTable: View {
    @Environment(AppModel.self) private var model
    let lookup: TrafficLookup

    var body: some View {
        let _ = model.trafficRevision
        Table(lookup.rows(model.ledger)) {
            TableColumn("Application") { Text(verbatim: $0.app.name) }
            TableColumn("Uploaded") { Text(Formatting.bytes($0.bytesOut)) }
            TableColumn("Downloaded") { Text(Formatting.bytes($0.bytesIn)) }
        }
        .navigationTitle("Traffic")
        .navigationSubtitle(lookup.title)
        .toolbar { Button("Show All Traffic") { model.askTraffic = nil } }
        .onDisappear { model.askTraffic = nil }
    }
}

enum ChatSource {
    case monitor(String, ClosedRange<Date>, String?)
    case traffic(TrafficLookup)
    case trackers(TrackerReportRange, String)

    var title: String {
        switch self {
        case .monitor: "Show in Network Monitor"
        case .traffic: "Show in Traffic"
        case .trackers: "Show in Trackers"
        }
    }

    func open(_ model: AppModel) {
        switch self {
        case .monitor(let query, let interval, let selected):
            model.navigate(to: .networkMonitor, search: query)
            model.searchText = query
            model.monitorFilter = MonitorFilter()
            model.selectTime(interval, now: model.clock())
            model.selectedConnectionID = selected
        case .traffic(let lookup):
            model.askTraffic = lookup
            model.navigate(to: .traffic)
        case .trackers(let range, let query):
            model.askTrackerRange = range
            model.navigate(to: .trackers, search: query)
            model.searchText = query
        }
    }
}

struct ChatAnswer: Identifiable {
    let id = UUID()
    let text: String
    var source: ChatSource?
    static var unsupported: Self { Self(text: "I can’t answer that from the recorded history.") }
    static var perServer: Self { Self(text: "Egron records traffic over time by app. Byte totals by server are unavailable.") }
}

@available(macOS 26, *)
@Generable
nonisolated struct TrafficQuestion {
    @Generable enum Lookup { case connections, uploads, downloads, destinations, trackers, explanation, serverBytes, unsupported }
    @Generable enum Period { case lastHour, lastDay, today, yesterday, lastNight, lastWeek, lastMonth, weekday, unsupported }
    @Generable enum Decision { case allow, deny, either }
    @Generable enum Direction { case incoming, outgoing, either }
    var lookup: Lookup
    var period: Period
    @Guide(description: "For weekday only, Sunday 1 through Saturday 7")
    var weekday: Int?
    @Guide(description: "Only an app name explicitly in the question")
    var app: String?
    @Guide(description: "Exact domain or IP from question")
    var host: String?
    @Guide(description: "Named service, e.g. Google")
    var service: String?
    var port: Int?
    @Guide(description: "tcp, udp, quic or icmp if specified")
    var transport: String?
    var decision: Decision
    var direction: Direction

    func interval(now: Date, calendar: Calendar = .current) -> ClosedRange<Date>? {
        let start = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: start) ?? start }
        switch period {
        case .today: return start...now
        case .yesterday: return day(-1)...start.addingTimeInterval(-1)
        case .lastNight:
            guard let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: day(-1)),
                  let morning = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: start) else { return nil }
            return evening...min(now, morning.addingTimeInterval(-1))
        case .lastHour: return now.addingTimeInterval(-3600)...now
        case .lastDay: return now.addingTimeInterval(-86400)...now
        case .lastWeek: return day(-6)...now
        case .lastMonth: return day(-29)...now
        case .weekday:
            guard let weekday, (1...7).contains(weekday) else { return nil }
            let offset = -((calendar.component(.weekday, from: now) - weekday + 7) % 7)
            return day(offset)...min(now, day(offset + 1).addingTimeInterval(-1))
        case .unsupported: return nil
        }
    }

    @MainActor func resolve(in model: AppModel) -> ChatAnswer {
        let now = model.clock()
        guard let span = interval(now: now), lookup != .unsupported else { return .unsupported }
        let values = [app, host, service, transport].compactMap { $0 }
        guard values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 253
            && $0.rangeOfCharacter(from: .controlCharacters) == nil }),
            port.map({ (1...65535).contains($0) }) ?? true,
            transport.map({ TransportProtocol(rawValue: $0.lowercased()) != nil }) ?? true else { return .unsupported }
        let simple = port == nil && transport == nil && decision == .either && direction == .either
        func answer(_ lines: [String], _ source: ChatSource, title: String) -> ChatAnswer {
            let result = lines.isEmpty ? "No information found" : lines.prefix(5).joined(separator: "\n")
            return ChatAnswer(text: title + "\n" + result, source: source)
        }
        switch lookup {
        case .unsupported: return .unsupported
        case .serverBytes: return .perServer
        case .uploads, .downloads:
            guard host == nil && service == nil else { return .perServer }
            guard simple else { return .unsupported }
            var id: String?
            if let app {
                let matches = model.ledger.apps.values.filter { $0.name.caseInsensitiveCompare(app) == .orderedSame }
                guard matches.count == 1 else { return ChatAnswer(text: "Choose one app with a unique name in Traffic.") }
                id = matches.first?.id
            }
            let daily = period != .lastNight && period != .lastDay && period != .lastHour
            let start: Date
            if daily { start = span.lowerBound }
            else {
                let end = TrafficLedger.bucketStart(span.upperBound, .hour)
                let first = period == .lastHour ? TrafficLedger.bucketStart(now, .minute) - 59 * 60
                    : period == .lastDay ? end - 23 * 3600 : TrafficLedger.bucketStart(span.lowerBound, .hour)
                start = Date(timeIntervalSince1970: TimeInterval(first))
            }
            let request = TrafficLookup(interval: start...span.upperBound, appID: id, uploadsFirst: lookup == .uploads, buckets: daily ? .d30 : period == .lastHour ? .h1 : .h24)
            let rows = request.rows(model.ledger).prefix(5).map {
                "\($0.app.name), \(Formatting.bytes($0.bytesOut)) uploaded, \(Formatting.bytes($0.bytesIn)) downloaded"
            }
            return answer(rows, .traffic(request), title: request.title)
        case .trackers:
            guard simple, host == nil, service == nil else { return .unsupported }
            let range: TrackerReportRange
            switch period {
            case .lastHour: range = .h1
            case .lastDay: range = .h24
            case .lastWeek: range = .d7
            case .lastMonth: range = .d30
            default: return .unsupported
            }
            let rows = model.trackerReport(range: range).apps.filter { item in
                app.map { item.app.name.localizedCaseInsensitiveContains($0) } ?? true
            }.prefix(5).map { "\($0.app.name), \($0.trackerCount) trackers, \($0.companies.prefix(3).joined(separator: ", "))" }
            return answer(rows, .trackers(range, app ?? ""), title: range.title)
        case .connections, .destinations, .explanation:
            var terms: [ConnectionQuery.Term] = []
            func add(_ field: ConnectionQuery.Field, _ value: String?) {
                if let value { terms.append(.init(field: field, value: value)) }
            }
            add(.app, app)
            if let host { add(IPAddress(host) == nil ? .host : .ip, host) }
            add(.service, service)
            add(.port, port.map(String.init))
            add(.proto, transport)
            if decision != .either { add(.verdict, decision == .deny ? "deny" : "allow") }
            if direction != .either { add(.dir, direction == .incoming ? "in" : "out") }
            let text = ConnectionQuery.join(tokens: terms, rest: "")
            let query = ConnectionQuery.parse(text)
            let context = model.searchContext(for: query)
            let flows = model.connections(activeIn: span).filter { query.matches($0, in: context) }
            var rows: [String] = []
            var selected: String?
            if lookup == .destinations {
                let groups = Dictionary(grouping: flows, by: { $0.endpoint.displayHost })
                rows = groups.sorted { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }
                    .prefix(5).map { "\($0.key), \($0.value.count) matching flows" }
            } else if lookup == .explanation {
                if let flow = flows.first(where: { $0.id == model.selectedConnectionID }) ?? flows.first {
                    selected = flow.id
                    let match = model.matchedRule(for: flow)
                    rows = ["\(flow.app.name), \(flow.endpoint.displayHost)", match.title, match.meta]
                }
            } else {
                rows = flows.prefix(5).map { "\($0.app.name), \($0.endpoint.displayHost), \($0.endpoint.portAndProtocol), \($0.verdict.action.title)" }
            }
            return answer(rows, .monitor(text, span, selected), title: [TrafficLookup.label(span), text].filter { !$0.isEmpty }.joined(separator: ", "))
        }
    }
}
#endif
