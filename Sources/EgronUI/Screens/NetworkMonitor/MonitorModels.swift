import SwiftUI
import EgronCore

/// One row of the monitor table: either a group (app, domain or country) or one server (flow) inside a group.
/// The outline and successive snapshots share these immutable rows. Passing a
/// reference avoids copying the connection and formatted fields for every visit.
nonisolated final class MonitorRow: Identifiable, Sendable {
    enum Kind { case group, server }

    let id: String
    let kind: Kind
    let grouping: ConnectionGrouping
    let title: String
    /// Server rows outside the Apps grouping show which application made the connection.
    let subtitle: String?
    let app: AppIdentity?
    let countryCode: String?
    let verdict: RuleBadge.Kind
    let location: String
    let network: String
    let interface: String
    let port: Int
    let portText: String
    let sent: UInt64
    let received: UInt64
    let lastSeen: Date
    let isLive: Bool
    let isIncoming: Bool
    var childCount: Int { servers.count }
    let servers: [MonitorRow]
    let connection: Connection?

    init(id: String, kind: Kind, grouping: ConnectionGrouping, title: String, subtitle: String?,
         app: AppIdentity?, countryCode: String?, verdict: RuleBadge.Kind, location: String,
         network: String, interface: String, port: Int, portText: String, sent: UInt64, received: UInt64,
         lastSeen: Date, isLive: Bool, isIncoming: Bool, servers: [MonitorRow] = [], connection: Connection?) {
        self.id = id
        self.kind = kind
        self.grouping = grouping
        self.title = title
        self.subtitle = subtitle
        self.app = app
        self.countryCode = countryCode
        self.verdict = verdict
        self.location = location
        self.network = network
        self.interface = interface
        self.port = port
        self.portText = portText
        self.sent = sent
        self.received = received
        self.lastSeen = lastSeen
        self.isLive = isLive
        self.isIncoming = isIncoming
        self.servers = servers
        self.connection = connection
    }

    var ruleRank: Int {
        switch verdict { case .allowed: 0; case .mixed: 1; case .denied: 2 }
    }
    var isGroup: Bool { kind == .group }
}

enum MonitorEmptyReason: Equatable {
    case noConnections
    case outOfRange(TrafficRange)
    case noneInSelection
    case noSearchResults(String)
    case filtered
}
