import Foundation

/// One time bucket of aggregated traffic.
public struct TrafficSample: Sendable, Codable, Hashable, Identifiable {
    public var bucketStart: Date
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    public var connections: Int
    public var denied: Int
    public var id: Date { bucketStart }

    public init(bucketStart: Date, bytesIn: UInt64 = 0, bytesOut: UInt64 = 0, connections: Int = 0, denied: Int = 0) {
        self.bucketStart = bucketStart; self.bytesIn = bytesIn; self.bytesOut = bytesOut; self.connections = connections; self.denied = denied
    }
}

public enum TrafficResolution: Int, Sendable, Codable, CaseIterable {
    case tenSeconds = 10, minute = 60, hour = 3600, day = 86400
}

/// Time ranges for traffic views. The Traffic screen shows all of them; the Network Monitor strip uses the
/// ones the design lists (5m, 1h, 24h, 7d, 30d, 12m).
public enum TrafficRange: String, Sendable, Codable, CaseIterable, Hashable, Identifiable {
    case m5, m15, h1, h24, d7, d30, m12
    public var id: String { rawValue }

    /// Short label: "5m", "15m", "1h", "24h", "7d", "30d", "12m".
    public var label: String {
        switch self { case .m5: "5m"; case .m15: "15m"; case .h1: "1h"; case .h24: "24h"; case .d7: "7d"; case .d30: "30d"; case .m12: "12m" }
    }
    /// "Last 5 minutes", "Last hour", "Last 12 months"
    public var title: String {
        switch self {
        case .m5: "Last 5 minutes"; case .m15: "Last 15 minutes"; case .h1: "Last hour"; case .h24: "Last 24 hours"
        case .d7: "Last 7 days"; case .d30: "Last 30 days"; case .m12: "Last 12 months"
        }
    }
    public var duration: TimeInterval {
        switch self {
        case .m5: 300; case .m15: 900; case .h1: 3600; case .h24: 86_400; case .d7: 604_800; case .d30: 2_592_000; case .m12: 31_536_000
        }
    }
    /// Storage resolution used to answer this range.
    public var resolution: TrafficResolution {
        switch self {
        case .m5: .tenSeconds; case .m15, .h1: .minute; case .h24: .hour; case .d7, .d30, .m12: .day
        }
    }
    /// The ranges of the Network Monitor's strip.
    public static let monitorRanges: [TrafficRange] = [.m5, .h1, .h24, .d7, .d30, .m12]
}

public struct TrafficTotals: Sendable, Hashable, Codable {
    public var bytesIn: UInt64 = 0
    public var bytesOut: UInt64 = 0
    public var connections: Int = 0
    public var denied: Int = 0
    public init(bytesIn: UInt64 = 0, bytesOut: UInt64 = 0, connections: Int = 0, denied: Int = 0) {
        self.bytesIn = bytesIn; self.bytesOut = bytesOut; self.connections = connections; self.denied = denied
    }
}

public struct AppTraffic: Sendable, Hashable, Identifiable {
    public var app: AppIdentity
    public var bytesIn: UInt64
    public var bytesOut: UInt64
    public var id: String { app.id }
    public var total: UInt64 { bytesIn + bytesOut }
    public init(app: AppIdentity, bytesIn: UInt64, bytesOut: UInt64) { self.app = app; self.bytesIn = bytesIn; self.bytesOut = bytesOut }
}

public struct DestinationStat: Sendable, Hashable, Identifiable {
    public var host: String
    public var countryCode: String
    public var connections: Int
    public var denied: Bool
    public var id: String { host }
    public init(host: String, countryCode: String, connections: Int, denied: Bool) {
        self.host = host; self.countryCode = countryCode; self.connections = connections; self.denied = denied
    }
}

public struct CountryStat: Sendable, Hashable, Identifiable {
    public var countryCode: String
    public var country: String
    public var connections: Int
    public var denied: Int
    public var bytes: UInt64
    public var id: String { countryCode }
    public init(countryCode: String, country: String, connections: Int, denied: Int, bytes: UInt64) {
        self.countryCode = countryCode; self.country = country; self.connections = connections; self.denied = denied; self.bytes = bytes
    }
}

/// Everything the Traffic screen shows for one range (and optional application filter).
public struct TrafficReport: Sendable, Hashable {
    public var range: TrafficRange
    public var appID: String?
    public var samples: [TrafficSample]
    public var totals: TrafficTotals
    public var topApps: [AppTraffic]
    public var topDestinations: [DestinationStat]
    public var countries: [CountryStat]

    public init(range: TrafficRange, appID: String?, samples: [TrafficSample], totals: TrafficTotals, topApps: [AppTraffic],
                topDestinations: [DestinationStat], countries: [CountryStat]) {
        self.range = range; self.appID = appID; self.samples = samples; self.totals = totals; self.topApps = topApps
        self.topDestinations = topDestinations; self.countries = countries
    }

    public static func empty(_ range: TrafficRange, appID: String? = nil) -> TrafficReport {
        TrafficReport(range: range, appID: appID, samples: [], totals: TrafficTotals(), topApps: [], topDestinations: [], countries: [])
    }
}
