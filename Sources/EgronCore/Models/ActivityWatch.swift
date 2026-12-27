import Foundation

public struct ActivityWatch: Sendable {
    public enum Signal: Sendable, Equatable {
        case upload(bytes: UInt64, typical: UInt64)
        case country(String)
        case changedProgram
    }

    public struct Finding: Identifiable, Sendable {
        public var id: String { app.id }
        public let app: AppIdentity
        public let signals: [Signal]
    }

    public let today: TrafficSample
    public let findings: [Finding]

    public init(ledger: TrafficLedger, connections: [Connection], pins: [AppRef], showLocations: Bool,
                now: Date, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: now)
        today = ledger.series(.d7, now: now, calendar: calendar).last ?? TrafficSample(bucketStart: start)
        let byApp = Dictionary(grouping: connections, by: { $0.app.id })
        var results: [Finding] = []
        for app in ledger.apps.values {
            let days = ledger.series(.d30, appID: app.id, now: now, calendar: calendar)
            guard let current = days.last, current.connections > 0 || current.bytesOut > 0 else { continue }
            let history = days.dropLast().filter { $0.connections > 0 || $0.bytesIn > 0 || $0.bytesOut > 0 }
            guard history.count >= 7 else { continue }
            let volumes = history.map(\.bytesOut).sorted()
            let middle = volumes.count / 2
            let low = volumes[(volumes.count - 1) / 2]
            let median = low + (volumes[middle] - low) / 2
            var signals: [Signal] = []
            if current.bytesOut >= 100 * 1024 * 1024, current.bytesOut / 20 >= median {
                signals.append(.upload(bytes: current.bytesOut, typical: median))
            }

            // Aggregated flows retain firstSeen across reopens. Only report a fresh destination.
            let flows = byApp[app.id] ?? []
            let recent = flows.filter { $0.lastSeen >= start && $0.lastSeen <= now }
            if showLocations {
                let prior = flows.filter { $0.firstSeen < start && $0.direction == .outgoing && $0.endpoint.geo?.isLocal == false }
                let known = Set(prior.compactMap { $0.endpoint.geo?.countryCode })
                if known.count == 1, prior.count >= 5 {
                    let countries = Set(recent.compactMap { flow -> String? in
                        guard flow.firstSeen >= start, flow.direction == .outgoing, let geo = flow.endpoint.geo,
                              !geo.isLocal, !known.contains(geo.countryCode) else { return nil }
                        return geo.country
                    })
                    signals += countries.sorted().map(Signal.country)
                }
            }
            let changed = recent.first { flow in
                flow.app.signing.cdhash != nil && pins.contains { $0.isChangedProgram(flow.app) }
            }
            if changed != nil { signals.append(.changedProgram) }
            if !signals.isEmpty { results.append(Finding(app: changed?.app ?? recent.first?.app ?? app, signals: signals)) }
        }
        findings = results.sorted { $0.id < $1.id }
    }
}
