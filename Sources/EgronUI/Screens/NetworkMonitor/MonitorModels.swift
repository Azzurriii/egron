import SwiftUI
import EgronCore

/// One row of the monitor table: either a group (app, domain or country) or one server (flow) inside a group.
/// Built once per model change by `MonitorViewModel`; cells only format values.
nonisolated struct MonitorRow: Identifiable, Sendable {
    enum Kind { case group, server }

    let id: String
    let kind: Kind
    let grouping: ConnectionGrouping
    /// Group title or server host (falls back to the address).
    let title: String
    /// Server rows outside the Apps grouping show which application made the connection.
    let subtitle: String?
    let app: AppIdentity?
    let countryCode: String?
    let verdict: RuleBadge.Kind
    let location: String
    let port: Int
    let portText: String
    let sent: UInt64
    let received: UInt64
    let lastSeen: Date
    let isLive: Bool
    let isIncoming: Bool
    /// Servers in a group; 0 for server rows.
    let childCount: Int
    var servers: [MonitorRow] = []
    /// The flow behind a server row.
    let connection: Connection?

    var ruleRank: Int {
        switch verdict { case .allowed: 0; case .mixed: 1; case .denied: 2 }
    }
    var isGroup: Bool { kind == .group }
}

/// Why the table is empty.
enum MonitorEmptyReason: Equatable {
    case noConnections
    case outOfRange(TrafficRange)
    case noSearchResults(String)
    case filtered
}
