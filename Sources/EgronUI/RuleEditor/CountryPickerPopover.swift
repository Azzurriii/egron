import SwiftUI
import EgronCore

/// Every country with a checkbox, and a search field. Countries already chosen when it opens are listed first.
struct CountryPickerPopover: View {
    @Binding var selection: Set<String>

    @State private var search = ""
    @State private var chosenFirst: Set<String> = []

    private struct Country: Identifiable {
        let id: String
        let name: String
    }

    private static let countries = CountryCode.all.map { Country(id: $0, name: displayLocale.localizedString(forRegionCode: $0) ?? CountryCode.name($0)) }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

    private var shown: [Country] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let found = query.isEmpty ? Self.countries : Self.countries.filter {
            $0.name.localizedStandardContains(query) || CountryCode.name($0.id).localizedStandardContains(query) || $0.id.caseInsensitiveCompare(query) == .orderedSame
        }
        return found.filter { chosenFirst.contains($0.id) } + found.filter { !chosenFirst.contains($0.id) }
    }

    var body: some View {
        let shown = shown
        VStack(spacing: 0) {
            TextField("Search countries", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(Theme.Spacing.s)
            List(shown) { country in
                Toggle(isOn: Binding(
                    get: { selection.contains(country.id) },
                    set: { on in if on { selection.insert(country.id) } else { selection.remove(country.id) } })) {
                    HStack(spacing: Theme.Spacing.s) {
                        CountryTag(country.id).accessibilityHidden(true)
                        Text(country.name).lineLimit(1)
                    }
                }
                .toggleStyle(.checkbox)
            }
            .listStyle(.plain)
            .overlay { if shown.isEmpty { ContentUnavailableView.search(text: search) } }
        }
        .frame(width: 300, height: 380)
        .onAppear { chosenFirst = selection }
    }
}
