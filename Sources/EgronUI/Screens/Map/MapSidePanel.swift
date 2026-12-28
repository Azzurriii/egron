import SwiftUI
import EgronCore

struct MapSidePanel: View {
    let aggregate: MapAggregate
    let selectedRows: [Connection]
    let selection: MapSelection
    let selectedFallbackName: String?
    let onSelect: (MapSelection) -> Void

    var body: some View {
        let cities = aggregate.cities(in: selection.countryCode)
        VStack(spacing: 0) {
            header
                .padding(Theme.Spacing.l)
            Divider()
            if aggregate.countries.isEmpty {
                ContentUnavailableView("No countries", systemImage: "globe.americas",
                                       description: Text("No connections match the current filters."))
            } else {
                List(selection: listSelection) {
                    if !cities.isEmpty, let stat = aggregate.stat(for: selection.countryCode) {
                        Section {
                            ForEach(cities) { pin in
                                PlaceRow(title: pin.placeName, glyph: nil, connections: pin.connections, denied: pin.denied,
                                         bytes: aggregate.pinBytes[pin.id] ?? 0, maximum: cities.first?.connections ?? 1,
                                         isSelected: pin.id == selection.cityID)
                                    .tag(Self.cityTag(pin.id))
                            }
                        } header: {
                            Text("Cities in \(stat.localizedCountry)", comment: "The value is a country.")
                        }
                    }
                    Section {
                        ForEach(aggregate.countries) { stat in
                            PlaceRow(title: stat.localizedCountry, glyph: stat.countryCode, connections: stat.connections, denied: stat.denied,
                                     bytes: stat.bytes, maximum: aggregate.maxCountryConnections,
                                     isSelected: stat.countryCode == selection.countryCode && selection.cityID == nil)
                                .tag(Self.countryTag(stat.countryCode))
                        }
                    } header: {
                        Text("All countries")
                    }
                }
                .listStyle(.inset)
                .accessibilityLabel("Places")
            }
        }
    }

    private static func countryTag(_ code: String) -> String { "country:\(code)" }
    private static func cityTag(_ id: String) -> String { "city:\(id)" }

    /// One list holds cities and countries; tags say which.
    private var listSelection: Binding<String?> {
        Binding(
            get: { selection.cityID.map(Self.cityTag) ?? selection.countryCode.map(Self.countryTag) },
            set: { tag in
                guard let tag else { return onSelect(MapSelection()) }
                if tag.hasPrefix("city:") {
                    let id = String(tag.dropFirst(5))
                    onSelect(MapSelection(countryCode: aggregate.pin(id: id)?.countryCode ?? selection.countryCode, cityID: id))
                } else {
                    onSelect(MapSelection(countryCode: String(tag.dropFirst(8))))
                }
            })
    }

    @ViewBuilder private var header: some View {
        if let code = selection.countryCode {
            let stat = aggregate.stat(for: code)
            let countryName = stat?.localizedCountry ?? selectedFallbackName ?? code
            let city = aggregate.pin(id: selection.cityID)
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                if selection.cityID != nil {
                    Button { onSelect(MapSelection(countryCode: code)) } label: {
                        Label("All of \(countryName)", systemImage: "chevron.left").font(.caption)
                    }
                    .buttonStyle(.link)
                    .help("Show every city in \(countryName)")
                }
                HStack(spacing: Theme.Spacing.s) {
                    CountryGlyph(code: code, size: 22)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(city?.placeName ?? countryName).font(.title3.weight(.semibold)).lineLimit(2)
                        if city != nil { Text(countryName).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }
                if let city {
                    stats(connections: city.connections, denied: city.denied, bytes: aggregate.pinBytes[city.id] ?? 0)
                } else if let stat {
                    stats(connections: stat.connections, denied: stat.denied, bytes: stat.bytes)
                } else {
                    Text("No connections match the current filters.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            ContentUnavailableView {
                Label("Nothing selected", systemImage: "hand.tap")
            } description: {
                Text("Click a country or pin on the map, or choose one below.")
            }
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func stats(connections: Int, denied: Int, bytes: UInt64) -> some View {
        HStack(spacing: 6) {
            StatTile(title: "Connections", value: Formatting.count(connections))
            StatTile(title: "Data", value: Formatting.bytes(bytes))
            StatTile(title: "Denied", value: Formatting.count(denied), tint: denied > 0 ? MapBarColor.denied : nil)
        }
        AllowedDeniedBar(connections: connections, denied: denied)
        Text(summaryLine).font(.caption).foregroundStyle(.secondary)
    }

    private var summaryLine: String {
        let apps = Set(selectedRows.map(\.app.id)).count
        let servers = Set(selectedRows.map { $0.endpoint.displayHost }).count
        var parts = [String(localized: "\(apps) applications"), String(localized: "\(servers) servers")]
        if selection.cityID == nil {
            let cities = Set(selectedRows.compactMap { $0.endpoint.geo?.hasCity == true ? $0.endpoint.geo?.id : nil }).count
            if cities > 0 { parts.append(String(localized: "\(cities) cities")) }
        }
        return parts.commaJoined
    }
}

/// Same system green and red as `Theme.allowed` / `Theme.denied`, resolved through AppKit: inside the vibrant
/// inspector the SwiftUI `Color.green` / `.red` fills rendered white in offscreen snapshots.
private enum MapBarColor {
    static let allowed = Color(nsColor: .systemGreen)
    static let denied = Color(nsColor: .systemRed)
}

private struct StatTile: View {
    let title: LocalizedStringKey, value: String
    var tint: Color?
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.semibold)).foregroundStyle(tint ?? .primary).tabularNumbers().lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }
}

private struct AllowedDeniedBar: View {
    let connections: Int, denied: Int
    var body: some View {
        let total = max(connections, 1)
        let deniedShare = Double(min(denied, connections)) / Double(total)
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(MapBarColor.allowed).frame(width: geo.size.width * (1 - deniedShare))
                if deniedShare > 0 {
                    Capsule().fill(MapBarColor.denied).frame(width: max(geo.size.width * deniedShare, 6))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel([String(localized: "\((1 - deniedShare).formatted(.percent.precision(.fractionLength(0)))) allowed", comment: "The value is a percentage."),
                             String(localized: "\(deniedShare.formatted(.percent.precision(.fractionLength(0)))) denied", comment: "The value is a percentage.")].commaJoined)
    }
}

struct CountryGlyph: View {
    @Environment(AppModel.self) private var model
    let code: String
    var size: CGFloat = 18
    var body: some View {
        Group {
            if CountryFlagImage.exists(code, in: model) { CountryFlagImage(code: code, width: size * 1.2) }
            else { Image(systemName: "globe").font(.system(size: size * 0.85)).foregroundStyle(.secondary) }
        }
        .frame(width: size * 1.35)
        .accessibilityHidden(true)
    }
}

/// A country (with its flag) or a city in the side panel list.
private struct PlaceRow: View {
    let title: String
    /// Country code for the flag; nil for a city row.
    let glyph: String?
    let connections: Int
    let denied: Int
    let bytes: UInt64
    let maximum: Int
    let isSelected: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            if let glyph { CountryGlyph(code: glyph) }
            else { Image(systemName: "mappin").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 18 * 1.35).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).lineLimit(1)
                bar
            }
            VStack(alignment: .trailing, spacing: 1) {
                Text(Formatting.count(connections)).tabularNumbers()
                Text(denied > 0 ? [String(localized: "\(denied) denied", comment: "Connections."), Formatting.bytes(bytes)].commaJoined : Formatting.bytes(bytes))
                    .font(.caption2).foregroundStyle(.secondary).tabularNumbers().lineLimit(1)
            }
            .layoutPriority(1)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([title, MapText.verdicts(connections: connections, denied: denied), Formatting.bytes(bytes)].commaJoined)
    }

    private var bar: some View {
        let share = max(Double(connections) / Double(max(maximum, 1)), 0.03)
        let deniedMajority = denied * 2 > connections
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(deniedMajority ? MapBarColor.denied : Theme.accent))
                    .frame(width: geo.size.width * min(share, 1))
            }
        }
        .frame(height: 3)
    }
}
