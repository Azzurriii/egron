import SwiftUI
import EgronCore

/// Inspector of the Map: the selected country's totals and the list of all countries.
struct MapSidePanel: View {
    let aggregate: MapAggregate
    /// Flows to the selected country under the current filters.
    let selectedRows: [Connection]
    let selectedCode: String?
    /// Name from the outline data, for a selected country that has no traffic.
    let selectedFallbackName: String?
    @Binding var selection: String?

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(Theme.Spacing.l)
            Divider()
            if aggregate.countries.isEmpty {
                ContentUnavailableView("No countries", systemImage: "globe.americas",
                                       description: Text("No connections match the current filters."))
            } else {
                List(selection: $selection) {
                    Section {
                        ForEach(aggregate.countries) { stat in
                            CountryRow(stat: stat, maximum: aggregate.maxCountryConnections, isSelected: stat.countryCode == selection)
                                .tag(stat.countryCode)
                        }
                    } header: {
                        Text("All countries")
                    }
                }
                .listStyle(.inset)
                .accessibilityLabel("All countries")
            }
        }
    }

    // MARK: Selected country

    @ViewBuilder private var header: some View {
        if let code = selectedCode {
            let stat = aggregate.stat(for: code)
            let name = stat?.country ?? selectedFallbackName ?? code
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HStack(spacing: Theme.Spacing.s) {
                    CountryGlyph(code: code, size: 22)
                    Text(name).font(.title3.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 0)
                }
                if let stat {
                    HStack(spacing: 6) {
                        StatTile(title: "Connections", value: Formatting.count(stat.connections))
                        StatTile(title: "Data", value: Formatting.bytes(stat.bytes))
                        StatTile(title: "Denied", value: Formatting.count(stat.denied), tint: stat.denied > 0 ? MapBarColor.denied : nil)
                    }
                    AllowedDeniedBar(connections: stat.connections, denied: stat.denied)
                    Text(summaryLine).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("No connections to this country match the current filters.").font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            ContentUnavailableView {
                Label("No country selected", systemImage: "hand.tap")
            } description: {
                Text("Click a country or pin on the map, or choose one below.")
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// "3 applications, 5 servers" (plus cities when the GeoIP database knows them).
    private var summaryLine: String {
        let apps = Set(selectedRows.map(\.app.id)).count
        let servers = Set(selectedRows.map { $0.endpoint.displayHost }).count
        var parts = ["\(apps) \(apps == 1 ? "application" : "applications")", "\(servers) \(servers == 1 ? "server" : "servers")"]
        let cities = Set(selectedRows.compactMap { $0.endpoint.geo?.hasCity == true ? $0.endpoint.geo?.city : nil }).count
        if cities > 0 { parts.append("\(cities) \(cities == 1 ? "city" : "cities")") }
        return parts.joined(separator: ", ")
    }
}

/// Same system green and red as `Theme.allowed` / `Theme.denied`, resolved through AppKit: inside the vibrant
/// inspector the SwiftUI `Color.green` / `.red` fills rendered white in offscreen snapshots.
private enum MapBarColor {
    static let allowed = Color(nsColor: .systemGreen)
    static let denied = Color(nsColor: .systemRed)
}

/// Small bordered number tile ("Connections 3,293").
private struct StatTile: View {
    let title: String, value: String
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

/// Allowed (green) and denied (red) share of a country's connections.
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
        .accessibilityLabel("\(Int(((1 - deniedShare) * 100).rounded())) percent allowed, \(Int((deniedShare * 100).rounded())) percent denied")
    }
}

/// Flag emoji for two-letter ISO codes, otherwise a globe. Decorative: the name is always next to it.
struct CountryGlyph: View {
    let code: String
    var size: CGFloat = 18
    var body: some View {
        Group {
            if let flag = CountryFlag.emoji(for: code) { Text(flag).font(.system(size: size)) }
            else { Image(systemName: "globe").font(.system(size: size * 0.85)).foregroundStyle(.secondary) }
        }
        .frame(width: size * 1.35)
        .accessibilityHidden(true)
    }
}

private struct CountryRow: View {
    let stat: CountryStat
    let maximum: Int
    let isSelected: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            CountryGlyph(code: stat.countryCode)
            VStack(alignment: .leading, spacing: 3) {
                Text(stat.country).lineLimit(1)
                bar
            }
            VStack(alignment: .trailing, spacing: 1) {
                Text(Formatting.count(stat.connections)).tabularNumbers()
                Text(stat.denied > 0 ? "\(Formatting.count(stat.denied)) denied, \(Formatting.bytes(stat.bytes))" : Formatting.bytes(stat.bytes))
                    .font(.caption2).foregroundStyle(.secondary).tabularNumbers().lineLimit(1)
            }
            .layoutPriority(1)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(stat.country), \(Formatting.count(stat.connections)) connections, \(Formatting.count(stat.denied)) denied, \(Formatting.bytes(stat.bytes))")
    }

    private var bar: some View {
        let share = max(Double(stat.connections) / Double(max(maximum, 1)), 0.03)
        let deniedMajority = stat.denied * 2 > stat.connections
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(deniedMajority ? MapBarColor.denied : Theme.accent))
                    .frame(width: geo.size.width * share)
            }
        }
        .frame(height: 3)
    }
}
