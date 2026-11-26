import SwiftUI
import EgronCore

/// "Connections to <country>": the flows behind the selected country, with the rule badge and a row action that
/// opens the flow in the Network Monitor.
struct MapConnectionsCard: View {
    let countryName: String?
    let rows: [Connection]
    let selectedCode: String?
    let onShowInMonitor: (Connection) -> Void

    @State private var selectedRow: Connection.ID?
    @State private var columns = TableColumnCustomization<Connection>()
    /// Width of the table: City is dropped when there is no room for it (inspector open at the minimum window size).
    @State private var tableWidth: CGFloat = 10_000

    private var hasCities: Bool { rows.contains { $0.endpoint.geo?.hasCity == true } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(countryName.map { "Connections to \($0)" } ?? "Connections").font(.egSectionTitle)
                Spacer()
                Button("Show in Network Monitor") { if let row = target { onShowInMonitor(row) } }
                    .buttonStyle(.link)
                    .disabled(target == nil)
                    .help("Open the selected connection (or the busiest one) in the Network Monitor")
            }
            .padding(.horizontal, Theme.Spacing.l).padding(.vertical, Theme.Spacing.s)
            Divider()
            if selectedCode == nil {
                ContentUnavailableView("No country selected", systemImage: "hand.tap",
                                       description: Text("Click a country or pin on the map to see its connections."))
            } else if rows.isEmpty {
                ContentUnavailableView("No connections", systemImage: "network.slash",
                                       description: Text("No connections to \(countryName ?? "this country") match the current filters."))
            } else {
                table
            }
        }
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .onChange(of: selectedCode) { selectedRow = nil }
        .onAppear { updateCityColumn() }
        .onChange(of: hasCities) { updateCityColumn() }
        .onChange(of: tableWidth) { updateCityColumn() }
    }

    /// The selected row, otherwise the busiest one.
    private var target: Connection? { rows.first { $0.id == selectedRow } ?? rows.first }

    /// A country-level GeoIP database never knows the city: hide the column instead of showing blanks.
    private func updateCityColumn() { columns[visibility: "city"] = hasCities && tableWidth >= 560 ? .automatic : .hidden }

    private var table: some View {
        Table(rows, selection: $selectedRow, columnCustomization: $columns) {
            TableColumn("Application") { c in
                HStack(spacing: 7) {
                    AppIconTile(app: c.app, size: 18)
                    Text(c.app.name).fontWeight(.medium).lineLimit(1)
                }
            }
            .width(min: 110, ideal: 160)
            .customizationID("application")
            TableColumn("Server") { c in
                Text(c.endpoint.displayHost).font(.egMonoSmall).lineLimit(1).truncationMode(.middle)
            }
            .width(min: 120, ideal: 240)
            .customizationID("server")
            TableColumn("City") { c in
                if let geo = c.endpoint.geo, geo.hasCity { Text(geo.city).foregroundStyle(.secondary).lineLimit(1) }
                else { Text("Unknown").foregroundStyle(.tertiary) }
            }
            .width(min: 64, ideal: 100)
            .customizationID("city")
            TableColumn("Connections") { c in
                Text(Formatting.count(c.connectionCount)).tabularNumbers()
            }
            .width(min: 76, ideal: 90)
            .alignment(.trailing)
            .customizationID("connections")
            TableColumn("Data") { c in
                Text(Formatting.bytes(c.bytesSent + c.bytesReceived)).tabularNumbers().foregroundStyle(.secondary)
            }
            .width(min: 56, ideal: 76)
            .alignment(.trailing)
            .customizationID("data")
            TableColumn("Rule") { c in RuleBadge(action: c.verdict.action) }
                .width(44)
                .customizationID("rule")
        }
        .contextMenu(forSelectionType: Connection.ID.self) { ids in
            if let c = rows.first(where: { ids.contains($0.id) }) {
                Button("Show in Network Monitor") { onShowInMonitor(c) }
            }
        } primaryAction: { ids in
            if let c = rows.first(where: { ids.contains($0.id) }) { onShowInMonitor(c) }
        }
        .tableStyle(.inset)
        .scrollContentBackground(.hidden)
        .onWidthChange { tableWidth = $0 }
    }
}
