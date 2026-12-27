import SwiftUI
import MapKit
import EgronCore

struct MapScreen: View {
    @Environment(AppModel.self) private var model
    @AppStorage("map.range") private var range: TrafficRange = .h24
    @AppStorage("map.show") private var show: MapShow = .all
    @AppStorage("map.lines") private var showLines = true
    @AppStorage("map.panel") private var showPanel = true
    @AppStorage("map.cityPromptDismissed") private var cityPromptDismissed = false
    @AppStorage("map.style") private var style: MapStyleChoice = .standard
    @AppStorage("map.connectionsPanel") private var showConnections = true
    @State private var appID: String?
    @State private var geometryCache = MapGeometryCache()

    var body: some View {
        // With locations turned off nothing about where connections go is read or shown.
        let connections = model.settings.showLocations ? mapConnections : []
        let aggregate = MapAggregate.make(from: connections, show: show, appID: appID)
        let hasLocations = connections.contains { $0.endpoint.geo.map { !$0.isLocal } ?? false }
        let selection = model.settings.showLocations ? currentSelection : MapSelection()
        let rows = selectedRows(selection, from: connections)

        content(aggregate: aggregate, hasLocations: hasLocations, selection: selection, rows: rows)
            .navigationTitle(Route.map.title)
            .navigationSubtitle(subtitle(aggregate))
            .toolbar { toolbar(aggregate: aggregate) }
            .screenInspector(isPresented: $showPanel) {
                MapSidePanel(aggregate: aggregate, selectedRows: rows, selection: selection,
                             selectedFallbackName: selection.countryCode.flatMap { model.worldMap.country(code: $0)?.name },
                             onSelect: select)
            }
            .onAppear { model.loadDetailedWorldMap() }
            .onChange(of: range) { model.timeSelection = nil }
            .focusedSceneValue(\.mapConnectionsPanel, $showConnections)
    }

    private var currentSelection: MapSelection {
        MapSelection(countryCode: model.selectedCountryCode, cityID: model.selectedCountryCode == nil ? nil : model.selectedCityID)
    }

    private func select(_ new: MapSelection) {
        model.selectedCountryCode = new.countryCode
        model.selectedCityID = new.countryCode == nil ? nil : new.cityID
    }

    @ViewBuilder
    private func content(aggregate: MapAggregate, hasLocations: Bool, selection: MapSelection, rows: [Connection]) -> some View {
        if !model.settings.showLocations {
            ContentUnavailableView {
                Label("Locations are turned off", systemImage: "location.slash")
            } description: {
                Text("Egron isn’t showing where connections go. Turn locations on to see them on the map.")
            } actions: {
                Button("Turn On Locations") { model.updateSettings { $0.showLocations = true } }
            }
        } else if model.worldMap.isEmpty {
            EmptyState("Map unavailable", systemImage: "map",
                       message: "The bundled world map data could not be loaded, so there is nothing to draw the connections on.")
        } else if !hasLocations {
            EmptyState("No locations yet", systemImage: "globe.americas",
                       message: String(localized: "Destinations appear on the map once connections with a known location are seen in \(model.timeSelection == nil ? NSLocalizedString(range.title, comment: "Display label").lowercased() : String(localized: "the selected time"))."))
        } else {
            MapSplit(showConnections: showConnections) {
                mapCard(aggregate: aggregate, selection: selection)
            } connections: {
                MapConnectionsCard(placeName: placeName(selection, aggregate: aggregate), rows: rows, selection: selection,
                                   onShowInMonitor: showInMonitor, isExpanded: $showConnections)
            }
            .padding(Theme.Spacing.screen)
        }
    }

    private func mapCard(aggregate: MapAggregate, selection: MapSelection) -> some View {
        let geometry = geometryCache.geometry(for: model.worldMap)
        let detail = geometryCache.detail(for: model.detailedWorldMap)
        let home = model.homeLocation.flatMap { MapProjection.project(latitude: $0.latitude, longitude: $0.longitude) }
        return VStack(spacing: 0) {
            if model.isCountryLevelGeoIP, model.canDownloadCityDatabase, !cityPromptDismissed || model.cityDatabaseActivity != .idle {
                CityDatabasePrompt(onDismiss: { cityPromptDismissed = true })
                Divider()
            }
            mapView(geometry: geometry, detail: detail, aggregate: aggregate, home: home, selection: selection)
                .overlay {
                    if aggregate.countries.isEmpty {
                        ContentUnavailableView("No matching connections", systemImage: "line.3.horizontal.decrease.circle",
                                               description: Text("Nothing matches the current filters. Change Show or the application."))
                            .padding(Theme.Spacing.l)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    }
                }
            Divider()
            footer(hasHome: home != nil)
        }
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }

    @ViewBuilder
    private func mapView(geometry: MapGeometry, detail: MapGeometry?, aggregate: MapAggregate, home: CGPoint?, selection: MapSelection) -> some View {
        if style.usesAppleMaps {
            let coordinate = model.homeLocation.flatMap { h in
                MapProjection.isValid(latitude: h.latitude, longitude: h.longitude)
                    ? CLLocationCoordinate2D(latitude: h.latitude, longitude: h.longitude) : nil
            }
            AppleMapView(style: style, geometry: geometry, aggregate: aggregate, home: coordinate,
                         showLines: showLines && coordinate != nil, selection: selection, onSelect: select, homeMenu: homeMenu)
                .id(style)
        } else {
            MapCanvasView(geometry: geometry, detail: detail, aggregate: aggregate, home: home, showLines: showLines && home != nil,
                          selection: selection, homeMenu: homeMenu, onSelect: select)
        }
    }

    private var homeMenu: MapHomeMenu {
        MapHomeMenu(isPinned: model.settings.homeLocationSource == .pinned,
                    pin: { model.pinHomeLocation(latitude: $0.latitude, longitude: $0.longitude) },
                    removePin: { model.removePinnedHomeLocation() })
    }

    private func footer(hasHome: Bool) -> some View {
        HStack(spacing: Theme.Spacing.l) {
            if hasHome && showLines {
                LegendLine(label: "Allowed", colour: Theme.accent, dash: [])
                LegendLine(label: "Denied", colour: Theme.denied, dash: [4, 3])
            }
            Label("Dot size shows connections", systemImage: "circle.fill").labelStyle(LegendLabelStyle())
            if !model.isCountryLevelGeoIP {
                Label("Stacked dots group nearby cities", systemImage: "circle.circle.fill").labelStyle(LegendLabelStyle())
            }
            Spacer(minLength: 0)
            if let db = model.geoDatabase, db.isCityLevel {
                Text("Cities by DB-IP").foregroundStyle(.tertiary)
            }
        }
        .font(.caption)
        .padding(.horizontal, Theme.Spacing.m).padding(.vertical, Theme.Spacing.s)
    }

    private func subtitle(_ aggregate: MapAggregate) -> String {
        let n = aggregate.countries.count
        var parts = [model.timeSelection.map { TimeSelection.text($0) } ?? NSLocalizedString(range.title, comment: "Time range"), n == 1 ? String(localized: "1 country") : String(localized: "\(n) countries")]
        let cities = aggregate.pins.filter(\.hasCity).count
        if cities > 0 { parts.append(DisplayCount.cities(cities)) }
        parts.append(String(localized: "locations are approximate"))
        return parts.joined(separator: ", ")
    }

    @ToolbarContentBuilder
    private func toolbar(aggregate: MapAggregate) -> some ToolbarContent {
        if model.timeSelection != nil {
            ToolbarItem(placement: .primaryAction) { TimeSelectionButton() }
        }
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

            Menu {
                Picker("Map Style", selection: $style) {
                    ForEach(MapStyleChoice.allCases) { choice in
                        Label {
                            Text(LocalizedStringKey(choice.title))
                            Text(choice.detail)
                        } icon: {
                            Image(systemName: choice.systemImage)
                        }
                        .tag(choice)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Map Style", systemImage: style.systemImage)
            }
            .help(style.usesAppleMaps ? String(localized: "Map style: \(NSLocalizedString(style.title, comment: "Display label")). Map imagery is loaded from Apple.") : String(localized: "Map style: Outlines, drawn by Egron and available offline"))

            Picker("Time range", selection: $range) {
                ForEach(TrafficRange.allCases) { Text(LocalizedStringKey($0.title)).tag($0) }
            }
            .pickerStyle(.menu)
            .help("Time range")

            Toggle(isOn: $showLines) {
                Label("Show connection lines", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
            }
            .toggleStyle(.button)
            .disabled(model.homeLocation == nil)
            .help(model.homeLocation == nil ? "Connection lines need your location. Right-click the map and choose Set My Location Here." : "Show connection lines")

            Toggle(isOn: $showConnections.animation(.smooth(duration: 0.25))) {
                Label("Connections Panel", systemImage: "rectangle.bottomthird.inset.filled")
            }
            .toggleStyle(.button)
            .help(showConnections ? "Hide Connections Panel" : "Show Connections Panel")
            .accessibilityLabel(showConnections ? "Hide Connections Panel" : "Show Connections Panel")

            Toggle(isOn: $showPanel) { Label("Places Panel", systemImage: "sidebar.trailing") }
                .toggleStyle(.button)
                .keyboardShortcut("i", modifiers: [.command, .option])
                .help(showPanel ? "Hide Places Panel" : "Show Places Panel")
                .accessibilityLabel(showPanel ? "Hide Places Panel" : "Show Places Panel")
        }
    }

    private var locatedApps: [AppIdentity] {
        var seen = Set<String>()
        var apps: [AppIdentity] = []
        guard model.settings.showLocations else { return apps }
        for c in model.connections where c.endpoint.geo.map({ !$0.isLocal }) ?? false && seen.insert(c.app.id).inserted { apps.append(c.app) }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The connections in the map's range, or active in the time selected on a traffic chart.
    private var mapConnections: [Connection] {
        model.timeSelection.map { model.connections(activeIn: $0) } ?? model.connectionsInRange(range)
    }

    private func selectedRows(_ selection: MapSelection, from connections: [Connection]) -> [Connection] {
        guard let code = selection.countryCode else { return [] }
        return connections
            .filter { $0.endpoint.geo?.countryCode == code && (appID == nil || $0.app.id == appID) && show.includes($0) && selection.includes($0) }
            .sorted { $0.connectionCount > $1.connectionCount }
    }

    /// "Paris, France", or the country alone; nil with nothing selected.
    private func placeName(_ selection: MapSelection, aggregate: MapAggregate) -> String? {
        guard let code = selection.countryCode else { return nil }
        let country = aggregate.stat(for: code)?.country ?? model.worldMap.country(code: code)?.name ?? code
        if let city = aggregate.pin(id: selection.cityID) { return "\(city.placeName), \(country)" }
        return country
    }

    /// The Network Monitor lists a shorter window by default: widen it when the flow would not be listed.
    private func showInMonitor(_ c: Connection) {
        let age = Date().timeIntervalSince(c.lastSeen)
        if age > model.monitorRange.duration {
            let needed = TrafficRange.allCases.first { $0.duration >= age } ?? .m12
            model.monitorRange = needed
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


/// The map above the connections panel, with a handle between them to share the height. Only this view
/// reads the saved height, so a drag lays these two out again without working out the whole screen each time.
private struct MapSplit<MapCard: View, Connections: View>: View {
    let showConnections: Bool
    @ViewBuilder let map: MapCard
    @ViewBuilder let connections: Connections
    @AppStorage("map.connectionsHeight") private var connectionsHeight: Double = 240
    @State private var resizeStart: Double?

    var body: some View {
        GeometryReader { geo in
            let height = clampedConnectionsHeight(in: geo.size.height)
            VStack(spacing: 0) {
                map.frame(maxHeight: .infinity)
                if showConnections {
                    resizeHandle(total: geo.size.height)
                } else {
                    Spacer().frame(height: Theme.Spacing.m)
                }
                connections.frame(height: showConnections ? height : nil)
            }
        }
    }

    private static var minMapHeight: Double { 240 }
    private static var minConnectionsHeight: Double { 150 }

    /// The connections card keeps its height unless the window is too short, where the map keeps its minimum.
    private func clampedConnectionsHeight(in total: CGFloat) -> CGFloat {
        let available = Double(total) - Self.minMapHeight - Double(Theme.Spacing.m)
        return CGFloat(max(Self.minConnectionsHeight, min(connectionsHeight, available)))
    }

    /// The gap between the cards; drag it to share the height between them.
    private func resizeHandle(total: CGFloat) -> some View {
        Capsule()
            .fill(Color.secondary.opacity(resizeStart == nil ? 0.35 : 0.7))
            .frame(width: 36, height: 4)
            .frame(maxWidth: .infinity)
            .frame(height: Theme.Spacing.m)
            .contentShape(Rectangle())
            .pointerStyle(.rowResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = resizeStart ?? Double(clampedConnectionsHeight(in: total))
                    resizeStart = start
                    let maximum = Double(total) - Self.minMapHeight - Double(Theme.Spacing.m)
                    connectionsHeight = min(max(start - value.translation.height, Self.minConnectionsHeight), max(maximum, Self.minConnectionsHeight))
                }
                .onEnded { _ in resizeStart = nil })
            .help("Drag to resize the connections panel")
            .accessibilityHidden(true)
    }
}

#Preview("Map") { MapScreen().environment(AppModel.preview).frame(width: 1100, height: 700) }

extension FocusedValues {
    /// Whether the Map's connections panel is open, for the View menu while the Map is on screen.
    @Entry public var mapConnectionsPanel: Binding<Bool>?
}

/// View menu items for the Map screen, enabled only while it is shown.
public struct MapCommands: Commands {
    @FocusedBinding(\.mapConnectionsPanel) private var showConnections

    public init() {}

    public var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button(showConnections == true ? "Hide Connections Panel" : "Show Connections Panel") {
                withAnimation(.smooth(duration: 0.25)) { showConnections?.toggle() }
            }
            .keyboardShortcut("y", modifiers: [.command, .shift])
            .disabled(showConnections == nil)
        }
    }
}
