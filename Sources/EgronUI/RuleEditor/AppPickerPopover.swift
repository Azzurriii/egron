import SwiftUI
import EgronCore

/// Searchable list of applications: those Egron has seen, those running now, those installed, plus "Choose…".
struct AppPickerPopover: View {
    @Environment(AppModel.self) private var model
    let onPick: (AppCandidate) -> Void

    @State private var search = ""
    @State private var running: [AppCandidate] = []
    @State private var installed: [AppCandidate] = []
    @State private var isLoadingInstalled = true

    private var seen: [AppCandidate] { model.applications().map { AppCandidate(identity: $0.app) } }

    /// Sections without repeats: running first, then apps Egron has seen, then everything installed.
    private var sections: [(title: String, items: [AppCandidate])] {
        var taken = Set<String>()
        func unique(_ list: [AppCandidate]) -> [AppCandidate] {
            list.filter { matchesSearch($0) && taken.insert($0.id).inserted }
        }
        let r = unique(running), s = unique(seen), i = unique(installed)
        return [("Running", r), ("Seen by Egron", s), ("Installed", i)].filter { !$0.1.isEmpty }.map { (title: $0.0, items: $0.1) }
    }

    private func matchesSearch(_ c: AppCandidate) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty || c.name.localizedCaseInsensitiveContains(q) || (c.bundleID?.localizedCaseInsensitiveContains(q) ?? false)
    }

    var body: some View {
        let shown = sections
        VStack(spacing: 0) {
            TextField("Search applications", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(Theme.Spacing.s)
            List {
                ForEach(shown, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.items) { item in
                            Button { onPick(item) } label: {
                                HStack(spacing: Theme.Spacing.s) {
                                    AppIconTile(name: item.name, letter: String(item.name.first.map { Character($0.uppercased()) } ?? "?"),
                                                tileHex: item.tileHex, bundleID: item.bundleID, path: item.path, size: 20)
                                    Text(item.name).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if let id = item.bundleID { Text(id).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if shown.isEmpty {
                    if isLoadingInstalled { ProgressView().controlSize(.small) }
                    else { ContentUnavailableView.search(text: search) }
                }
            }
            Divider()
            HStack {
                Button("Choose…") { if let c = AppCatalog.chooseFile() { onPick(c) } }
                    .help("Pick an application or command-line tool from disk")
                Spacer()
            }
            .padding(Theme.Spacing.s)
        }
        .frame(width: 360, height: 420)
        .task {
            running = AppCatalog.running()
            installed = await Task.detached(priority: .userInitiated) { AppCatalog.installed() }.value
            isLoadingInstalled = false
        }
    }
}
