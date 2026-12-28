import SwiftUI
import EgronCore

struct TrafficScreen: View {
    @Environment(AppModel.self) private var model
    @State private var range: TrafficRange = .h24
    @State private var appID: String?
    @State private var confirmClear = false

    private var report: TrafficReport { model.trafficReport(range: range, appID: appID) }
    /// The filter menu lists every app with history in this range, even while one app is selected.
    private var appChoices: [AppIdentity] { model.trafficApplications(range: range) }

    private var appName: String? {
        guard let appID else { return nil }
        return appChoices.first { $0.id == appID }?.name ?? report.topApps.first { $0.app.id == appID }?.app.name ?? appID
    }

    private var isEmptyReport: Bool {
        let t = report.totals
        return t.bytesIn == 0 && t.bytesOut == 0 && t.connections == 0 && t.denied == 0
            && report.topApps.isEmpty && report.topDestinations.isEmpty && report.countries.isEmpty
    }

    var body: some View {
        content
            .navigationTitle(Route.traffic.title)
            .navigationSubtitle([range.localizedTitle, appName ?? String(localized: "all apps", comment: "After a time range: “Last hour, all apps”.")].commaJoined)
            .toolbar { toolbar }
            .onChange(of: range) { model.timeSelection = nil }
            .confirmationDialog("Clear traffic history?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) { model.clearHistory() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently deletes the traffic history, the recorded connections and the rule match counts stored on this Mac. It can’t be undone.")
            }
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        let report = report
        if isEmptyReport {
            emptyState
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    TrafficStatTiles(totals: report.totals, appName: appName)
                    TrafficChartCard(data: TrafficChartData(range: range, samples: report.samples), title: "Data over Time",
                                     selection: model.timeSelection, onSelect: { model.selectTime($0) })
                    panels(report)
                }
                .padding(Theme.Spacing.screen)
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Traffic Recorded", systemImage: "chart.bar.xaxis")
        } description: {
            Text(emptyMessage)
        } actions: {
            if appID != nil { Button("Show All Apps") { appID = nil } }
            if range != .m12 { Button("Show Last 12 Months") { range = .m12 } }
        }
    }

    private var emptyMessage: String {
        var text = appName.map { [String(localized: "No traffic from \($0) \(range.localizedPhrase).", comment: "An application, then a time range: “No traffic from Safari in the last hour.”")] }
            ?? [String(localized: "No traffic \(range.localizedPhrase).", comment: "The value is a time range: “No traffic in the last hour.”"),
                String(localized: "Traffic is recorded as apps use the network.")]
        if case .unavailable = model.status { text.append(String(localized: "Status.Sentence", defaultValue: "\(model.statusText).", comment: "The filter’s status as a sentence of its own: “Filter off.”")) }
        return text.sentenceJoined
    }

    /// The countries panel is left out when the user turned locations off.
    private func panels(_ report: TrafficReport) -> some View {
        let apps = TopApplicationsCard(apps: report.topApps, canFilter: appID == nil, onOpen: { openMonitor(search: $0.app.name) },
                                       onFilter: { appID = $0.app.id })
        let destinations = TopDestinationsCard(destinations: report.topDestinations, onOpen: { openMonitor(search: $0.host) })
        let countries = CountriesCard(countries: report.countries, onOpen: { openMonitor(search: $0.localizedCountry) })
        let showCountries = model.settings.showLocations
        return ViewThatFits(in: .horizontal) {
            Grid(alignment: .top, horizontalSpacing: Theme.Spacing.l, verticalSpacing: Theme.Spacing.l) {
                GridRow {
                    apps.frame(minWidth: 280).gridCellColumns(1)
                    destinations.frame(minWidth: 280)
                    if showCountries { countries.frame(minWidth: 280) }
                }
            }
            Grid(alignment: .top, horizontalSpacing: Theme.Spacing.l, verticalSpacing: Theme.Spacing.l) {
                GridRow { apps.frame(minWidth: 280); destinations.frame(minWidth: 280) }
                if showCountries { GridRow { countries.gridCellColumns(2) } }
            }
            VStack(spacing: Theme.Spacing.l) { apps; destinations; if showCountries { countries } }
        }
    }

    private func openMonitor(search: String) { model.navigate(to: .networkMonitor, search: search) }

    // MARK: - Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if model.timeSelection != nil {
            ToolbarItemGroup {
                TimeSelectionButton()
                Button("Show Connections", systemImage: "list.bullet") { model.navigate(to: .networkMonitor) }
                    .help("Show the connections active in the selected time")
            }
        }
        ToolbarItem {
            PillSegmented(selection: $range, options: TrafficRange.allCases.map { ($0, $0.localizedLabel) }, accessibilityLabel: "Time range")
        }
        ToolbarItem {
            Menu {
                Picker("Application", selection: $appID) {
                    Text("All Apps").tag(String?.none)
                    if !appChoices.isEmpty { Divider() }
                    ForEach(appChoices) { app in Text(app.name).tag(Optional(app.id)) }
                    if let appID, !appChoices.contains(where: { $0.id == appID }) { Text(appName ?? appID).tag(Optional(appID)) }
                }
                .pickerStyle(.inline)
            } label: {
                Label(appName ?? String(localized: "All Apps"), systemImage: "square.grid.2x2")
            }
            .help("Show traffic for one application")
            .accessibilityLabel("Application filter")
            .accessibilityValue(appName ?? String(localized: "All Apps"))
        }
        ToolbarItemGroup {
            Menu {
                ForEach(TrafficExportKind.allCases) { kind in
                    Button(kind.menuTitle, systemImage: kind.systemImage) { export(kind) }
                }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .disabled(isEmptyReport)
            .help("Export the traffic shown")
            .accessibilityLabel("Export Traffic")
            Button { confirmClear = true } label: { Label("Clear History…", systemImage: "trash") }
                .disabled(isEmptyReport && model.connections.isEmpty)
                .help("Delete all recorded traffic history")
                .accessibilityLabel("Clear History")
        }
    }

    // MARK: - Data

    private func export(_ kind: TrafficExportKind) {
        guard model.requirePro(.trafficExport) else { return }
        if let error = TrafficExporter.save(kind, report: report) { model.lastError = error }
    }
}

private struct TrafficStatTiles: View {
    let totals: TrafficTotals
    let appName: String?

    private struct Tile: Identifiable {
        let id: String, label: String, value: String, caption: String, color: Color
    }

    private var tiles: [Tile] {
        let allowed = max(0, totals.connections - totals.denied)
        return [
            Tile(id: "in", label: String(localized: "Downloaded"), value: Formatting.bytes(totals.bytesIn), caption: appName.map { String(localized: "Received by \($0)", comment: "The value is an application.") } ?? String(localized: "Received by all apps"), color: Theme.incoming),
            Tile(id: "out", label: String(localized: "Uploaded"), value: Formatting.bytes(totals.bytesOut), caption: appName.map { String(localized: "Sent by \($0)", comment: "The value is an application.") } ?? String(localized: "Sent by all apps"), color: Theme.outgoing),
            Tile(id: "conn", label: String(localized: "Connections"), value: Formatting.count(totals.connections), caption: String(localized: "As recorded at the time"), color: .secondary),
            Tile(id: "allowed", label: String(localized: "Allowed"), value: Formatting.count(allowed), caption: String(localized: "Allowed when they happened"), color: Theme.allowed),
            Tile(id: "denied", label: String(localized: "Denied"), value: Formatting.count(totals.denied), caption: String(localized: "Denied when they happened"), color: Theme.denied),
        ]
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Theme.Spacing.m) { ForEach(tiles) { tile($0).frame(minWidth: 150) } }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: Theme.Spacing.m, alignment: .top)], spacing: Theme.Spacing.m) {
                ForEach(tiles) { tile($0) }
            }
        }
    }

    private func tile(_ t: Tile) -> some View {
        Card(padding: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(t.color).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(t.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text(t.value).font(.egStat).lineLimit(1).minimumScaleFactor(0.7)
                Text(t.caption).font(.caption).foregroundStyle(.secondary).lineLimit(1).tabularNumbers()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(t.label)
        .accessibilityValue([t.value, t.caption].commaJoined)
    }
}

#Preview("Traffic") { TrafficScreen().environment(AppModel.preview).frame(width: 1000, height: 700) }
#Preview("Traffic wide") { TrafficScreen().environment(AppModel.preview).frame(width: 1600, height: 800) }
