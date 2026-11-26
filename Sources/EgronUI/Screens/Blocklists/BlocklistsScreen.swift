import SwiftUI
import UniformTypeIdentifiers
import EgronCore

/// Blocklists: the lists Egron blocks against, an address checker, and an inspector for the selected list.
/// Everything is local. Lists come from files the user imports; nothing is downloaded by this screen.
struct BlocklistsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var sortOrder = [KeyPathComparator(\Blocklist.sortOrder)]
    @State private var showsInspector = true
    @State private var removalTarget: UUID?
    @State private var isDropTargeted = false
    @State private var importsInFlight = 0
    /// Width of the table: Contains, Updated and Source are dropped when there is no room for them.
    @State private var tableWidth: CGFloat = 10_000

    var body: some View {
        @Bindable var model = model
        let lists = visibleLists

        Group {
            if model.blocklists.isEmpty {
                emptyState
            } else {
                VStack(spacing: Theme.Spacing.m) {
                    BlocklistCheckCard(onShowList: show)
                    table(lists, selection: $model.selectedBlocklistID)
                }
                .padding(Theme.Spacing.screen)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { dropHighlight }
        .dropDestination(for: URL.self) { urls, _ in
            importFiles(urls)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .inspector(isPresented: $showsInspector) {
            BlocklistInspector(listID: model.selectedBlocklistID, onRemove: { removalTarget = $0 })
                .inspectorColumnWidth(min: 280, ideal: 300, max: 420)
        }
        .confirmationDialog(removalTitle, isPresented: Binding(get: { removalTarget != nil }, set: { if !$0 { removalTarget = nil } }),
                            titleVisibility: .visible, presenting: removalTarget) { id in
            Button("Remove List", role: .destructive) { model.removeBlocklist(id) }
            Button("Cancel", role: .cancel) {}
        } message: { id in
            Text(removalMessage(id))
        }
        .navigationTitle(Route.blocklists.title)
        .toolbar {
            ScreenTitleItem(Route.blocklists.title, subtitle: subtitle)
            if importsInFlight > 0 {
                ToolbarStatusItem { ProgressView().controlSize(.small).help("Importing").accessibilityLabel("Importing") }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Import List…", systemImage: "square.and.arrow.down") { importFiles(BlocklistFiles.chooseFiles()) }
                    .keyboardShortcut("o")
                    .help("Import a text file of domains, addresses or ranges")
                Button("Inspector", systemImage: "sidebar.right") { showsInspector.toggle() }
                    .help(showsInspector ? "Hide Inspector" : "Show Inspector")
                    .accessibilityLabel(showsInspector ? "Hide inspector" : "Show inspector")
            }
        }
    }

    // MARK: Header text

    private var subtitle: String {
        let t = model.blocklistTotals
        guard t.lists > 0 else { return "No lists" }
        let on = model.blocklists.filter(\.isEnabled).count
        return "\(on) of \(t.lists) \(t.lists == 1 ? "list" : "lists") on, \(Formatting.count(t.activeEntries)) active entries, \(Formatting.count(t.blockedToday)) blocked today"
    }

    // MARK: Data

    private var visibleLists: [Blocklist] {
        let needle = model.searchText.trimmingCharacters(in: .whitespaces)
        let filtered = needle.isEmpty ? model.blocklists : model.blocklists.filter {
            $0.name.localizedCaseInsensitiveContains(needle) || $0.location.localizedCaseInsensitiveContains(needle)
                || $0.sourceTitle.localizedCaseInsensitiveContains(needle) || $0.summary.localizedCaseInsensitiveContains(needle)
        }
        return filtered.sorted(using: sortOrder)
    }

    private func show(_ id: UUID) {
        model.selectedBlocklistID = id
        showsInspector = true
    }

    // MARK: Table

    private func table(_ lists: [Blocklist], selection: Binding<UUID?>) -> some View {
        Table(lists, selection: selection, sortOrder: $sortOrder) {
            TableColumn("On") { list in
                Toggle("Enable \(list.name)", isOn: model.blocklistEnabledBinding(list.id))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            .width(44)

            TableColumn("List", value: \Blocklist.name) { list in
                VStack(alignment: .leading, spacing: 1) {
                    Text(list.name).fontWeight(.medium).lineLimit(1)
                    Text(list.sourceDescription).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .dimmed(!list.isEnabled)
            }
            .width(min: 150, ideal: 260)

            if tableWidth >= 700 {
                TableColumn("Contains") { list in
                    Text(BlocklistKindsCache.kinds(for: list)).dimmed(!list.isEnabled)
                }
                .width(min: 70, ideal: 110)
            }

            if tableWidth >= 540 {
                TableColumn("Source", value: \Blocklist.sourceTitle) { list in
                    Label(list.sourceTitle, systemImage: list.sourceSymbol).dimmed(!list.isEnabled)
                }
                .width(min: 76, ideal: 100)
            }

            TableColumn("Entries", value: \Blocklist.entryCount) { list in
                Text(Formatting.count(list.entryCount)).tabularNumbers().dimmed(!list.isEnabled)
            }
            .width(min: 56, ideal: 80)
            .alignment(.numeric)

            if tableWidth >= 700 {
                TableColumn("Updated", value: \Blocklist.updatedAt) { list in
                    Text(list.updatedText).tabularNumbers().lineLimit(1).dimmed(!list.isEnabled)
                }
                .width(min: 76, ideal: 130)
            }

            TableColumn("Blocked", value: \Blocklist.blockedToday) { list in
                Text(list.isEnabled ? Formatting.count(list.blockedToday) : "Off").tabularNumbers().dimmed(!list.isEnabled)
            }
            .width(min: 56, ideal: 70)
            .alignment(.numeric)

            TableColumn("Status", value: \Blocklist.statusTitle) { list in
                TagLabel(list.status.title, tone: list.statusTone)
            }
            .width(min: 76, ideal: 100)
        }
        .onWidthChange { tableWidth = $0 }
        .contextMenu(forSelectionType: UUID.self) { ids in
            contextMenu(for: ids)
        } primaryAction: { ids in
            if let id = ids.first { show(id) }
        }
        .onDeleteCommand { if let id = model.selectedBlocklistID { removalTarget = id } }
        .overlay {
            if lists.isEmpty { ContentUnavailableView.search(text: model.searchText) }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
    }

    @ViewBuilder private func contextMenu(for ids: Set<UUID>) -> some View {
        if let id = ids.first, let list = model.blocklists.first(where: { $0.id == id }) {
            Button(list.isEnabled ? "Disable" : "Enable") { model.toggleBlocklist(id) }
            Button("Show Details") { show(id) }
            if list.importedFileURL != nil {
                Button("Reveal Source File in Finder") { BlocklistFiles.reveal(list, model: model) }
            }
            Divider()
            Button("Remove List…", role: .destructive) { removalTarget = id }
        }
    }

    // MARK: Empty state and drop

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Blocklists", systemImage: "shield.lefthalf.filled")
        } description: {
            Text("Import a text file with one domain, address or range per line, or drop a file here. Egron reads it as data only and never downloads lists.")
        } actions: {
            Button("Import List…") { importFiles(BlocklistFiles.chooseFiles()) }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
    }

    @ViewBuilder private var dropHighlight: some View {
        if isDropTargeted {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .background(Theme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .padding(Theme.Spacing.s)
                .overlay { Label("Drop to Import", systemImage: "square.and.arrow.down").font(.title3.weight(.semibold)).foregroundStyle(Theme.accent) }
                .allowsHitTesting(false)
        }
    }

    // MARK: Import

    private func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        importsInFlight += 1
        Task {
            defer { importsInFlight -= 1 }
            for url in urls {
                guard url.isFileURL else {
                    model.lastError = ModelError(title: "Couldn’t import “\(url.absoluteString)”",
                                                 message: "Only files on this Mac can be imported. Egron doesn’t download lists.")
                    continue
                }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let list = try await model.importBlocklist(url: url)   // a file that was imported before refreshes its list
                    show(list.id)
                } catch {
                    model.lastError = ModelError(title: "Couldn’t import “\(url.lastPathComponent)”", message: error.localizedDescription)
                }
            }
        }
    }

    // MARK: Removal

    private var removalTitle: String {
        removalTarget.flatMap { id in model.blocklists.first { $0.id == id } }.map { "Remove “\($0.name)”?" } ?? "Remove list?"
    }

    private func removalMessage(_ id: UUID) -> String {
        guard let list = model.blocklists.first(where: { $0.id == id }) else { return "" }
        var text = "Its \(Formatting.count(list.entryCount)) entries stop blocking and the list is removed from all profiles."
        text += " Your original file isn’t touched."
        let exceptions = model.exceptions(for: list).count
        if exceptions > 0 { text += " \(exceptions) exception \(exceptions == 1 ? "rule stays" : "rules stay") in Rules." }
        return text
    }
}

private extension View {
    /// Greys out the cells of lists that are turned off.
    func dimmed(_ off: Bool) -> some View { foregroundStyle(off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)) }
}

#Preview("Blocklists") { BlocklistsScreen().environment(AppModel.preview).frame(width: 1000, height: 700) }
