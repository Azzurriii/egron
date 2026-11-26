import SwiftUI
import EgronCore

/// Where connections go: an offline world map (outlines from `model.worldMap`), pins sized by connection count,
/// optional arcs from this Mac, and a side panel with the selected country and all countries.
struct MapScreen: View {
    @Environment(AppModel.self) private var model
    @AppStorage("map.range") private var range: TrafficRange = .h24
    @AppStorage("map.show") private var show: MapShow = .all
    @AppStorage("map.lines") private var showLines = true
    @AppStorage("map.panel") private var showPanel = true
    @State private var appID: String?
    @State private var geometryCache = MapGeometryCache()

    var body: some View {
        // With locations turned off nothing about where connections go is read or shown.
        let connections = model.settings.showLocations ? model.connectionsInRange(range) : []
        let aggregate = MapAggregate.make(from: connections, show: show, appID: appID)
        let hasLocations = connections.contains { $0.endpoint.geo.map { !$0.isLocal } ?? false }
        let selected = model.settings.showLocations ? model.selectedCountryCode : nil
        let rows = selectedRows(selected)

        content(aggregate: aggregate, hasLocations: hasLocations, selected: selected, rows: rows)
            .navigationTitle(Route.map.title)
            .navigationSubtitle(subtitle(countries: aggregate.countries.count))
            .toolbar { toolbar(aggregate: aggregate) }
            .inspector(isPresented: $showPanel) {
                MapSidePanel(aggregate: aggregate, selectedRows: rows, selectedCode: selected,
                             selectedFallbackName: selected.flatMap { model.worldMap.country(code: $0)?.name },
                             selection: Binding(get: { model.selectedCountryCode }, set: { model.selectedCountryCode = $0 }))
                    .inspectorColumnWidth(min: 280, ideal: 300, max: 420)
            }
    }

    // MARK: Content

    @ViewBuilder
    private func content(aggregate: MapAggregate, hasLocations: Bool, selected: String?, rows: [Connection]) -> some View {
        if !model.settings.showLocations {
            ContentUnavailableView {
                Label("Locations are turned off", systemImage: "location.slash")
            } description: {
                Text("Egron isn’t showing where connections go. Turn locations on to see them on the map; they come from a database on this Mac and nothing is sent anywhere.")
            } actions: {
                Button("Turn On Locations") { model.updateSettings { $0.showLocations = true } }
            }
        } else if model.worldMap.isEmpty {
            EmptyState("Map unavailable", systemImage: "map",
                       message: "The bundled world map data could not be loaded, so there is nothing to draw the connections on.")
        } else if !hasLocations {
            EmptyState("No locations yet", systemImage: "globe.americas",
                       message: "Destinations appear on the map once connections with a known location are seen in \(range.title.lowercased()).")
        } else {
            VSplitView {
                mapCard(aggregate: aggregate)
                    .frame(minHeight: 240)
                MapConnectionsCard(countryName: selected.map { name(for: $0, aggregate: aggregate) }, rows: rows, selectedCode: selected,
                                   onShowInMonitor: showInMonitor)
                    .frame(minHeight: 150)
            }
            .padding(Theme.Spacing.screen)
        }
    }

    private func mapCard(aggregate: MapAggregate) -> some View {
        let geometry = geometryCache.geometry(for: model.worldMap)
        let home = model.homeLocation.flatMap { MapProjection.project(latitude: $0.latitude, longitude: $0.longitude) }
        return VStack(spacing: 0) {
            MapCanvasView(geometry: geometry, aggregate: aggregate, home: home, showLines: showLines && home != nil,
                          selectedCode: model.selectedCountryCode,
                          onSelect: { model.selectedCountryCode = $0 })
                .overlay {
                    if aggregate.countries.isEmpty {
                        ContentUnavailableView("No matching connections", systemImage: "line.3.horizontal.decrease.circle",
                                               description: Text("Nothing matches the current filters. Change Show or the application."))
                            .padding(Theme.Spacing.l)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    }
                }
            Divider()
            footer(aggregate: aggregate, hasHome: home != nil)
        }
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }

    /// Legend and the honesty note about where locations come from.
    private func footer(aggregate: MapAggregate, hasHome: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: Theme.Spacing.l) {
                if hasHome && showLines {
                    LegendLine(label: "Allowed", colour: Theme.accent, dash: [])
                    LegendLine(label: "Denied", colour: Theme.denied, dash: [4, 3])
                }
                Label("Dot size shows connections", systemImage: "circle.fill").labelStyle(LegendLabelStyle())
                Spacer(minLength: 0)
            }
            Text(footnote(countryLevel: aggregate.isCountryLevel))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .padding(.horizontal, Theme.Spacing.m).padding(.vertical, Theme.Spacing.s)
    }

    private func footnote(countryLevel: Bool) -> String {
        countryLevel
            ? "Locations are approximate and country-level: they come from the local GeoIP database and no addresses leave this Mac."
            : "Locations are approximate and come from the local GeoIP database. No addresses leave this Mac."
    }

    private func subtitle(countries n: Int) -> String {
        "\(range.title), \(n) \(n == 1 ? "country" : "countries"), locations are approximate"
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private func toolbar(aggregate: MapAggregate) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            PillSegmented(selection: $show, options: MapShow.allCases.map { ($0, $0.title) }, accessibilityLabel: "Show")

            Menu {
                Picker("Application", selection: $appID) {
                    Text("All Apps").tag(String?.none)
                    Divider()
                    ForEach(locatedApps) { app in Text(app.name).tag(Optional(app.id)) }
                }
                .pickerStyle(.inline)
            } label: {
                Label(appID.flatMap { id in locatedApps.first { $0.id == id }?.name } ?? "All Apps", systemImage: "square.grid.2x2")
            }
            .help("Show connections of one application")

            Picker("Time range", selection: $range) {
                ForEach(TrafficRange.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .help("Time range")

            Toggle(isOn: $showLines) {
                Label("Show connection lines", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
            }
            .toggleStyle(.button)
            .disabled(model.homeLocation == nil)
            .help(model.homeLocation == nil ? "Connection lines need this Mac's location, which is not known" : "Show connection lines")

            Button { showPanel.toggle() } label: { Label("Country Panel", systemImage: "sidebar.trailing") }
                .help(showPanel ? "Hide the country panel" : "Show the country panel")
        }
    }

    /// Applications that connected to a located destination, for the application filter.
    private var locatedApps: [AppIdentity] {
        var seen = Set<String>()
        var apps: [AppIdentity] = []
        guard model.settings.showLocations else { return apps }
        for c in model.connections where c.endpoint.geo.map({ !$0.isLocal }) ?? false && seen.insert(c.app.id).inserted { apps.append(c.app) }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Helpers

    private func selectedRows(_ code: String?) -> [Connection] {
        guard let code else { return [] }
        return model.connections(inCountry: code, range: range, appID: appID).filter(show.includes)
    }

    private func name(for code: String, aggregate: MapAggregate) -> String {
        aggregate.stat(for: code)?.country ?? model.worldMap.country(code: code)?.name ?? code
    }

    /// The Network Monitor lists a shorter window by default: widen it when the flow would not be listed.
    private func showInMonitor(_ c: Connection) {
        let age = Date().timeIntervalSince(c.lastSeen)
        if age > model.monitorRange.duration {
            model.monitorRange = TrafficRange.allCases.first { $0.duration >= age } ?? .m12
        }
        model.showInMonitor(c)
    }
}

private struct LegendLine: View {
    let label: String
    let colour: Color
    let dash: [CGFloat]
    var body: some View {
        HStack(spacing: 6) {
            Path { $0.move(to: CGPoint(x: 1, y: 3)); $0.addLine(to: CGPoint(x: 21, y: 3)) }
                .stroke(colour, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: dash))
                .frame(width: 22, height: 6)
                .accessibilityHidden(true)
            Text(label).foregroundStyle(.secondary)
        }
    }
}

private struct LegendLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 7)).foregroundStyle(Theme.accent)
            configuration.title.foregroundStyle(.secondary)
        }
    }
}

#Preview("Map") { MapScreen().environment(AppModel.preview).frame(width: 1100, height: 700) }
