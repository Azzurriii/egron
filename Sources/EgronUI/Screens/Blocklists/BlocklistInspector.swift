import SwiftUI
import EgronCore

struct BlocklistInspector: View {
    @Environment(AppModel.self) private var model
    let listID: UUID?
    var onRemove: (UUID) -> Void

    @State private var showsReport = false
    @State private var showsEntries = false

    private static let previewCount = 8

    var body: some View {
        Group {
            if let id = listID, let list = model.blocklists.first(where: { $0.id == id }) {
                details(list)
            } else {
                ContentUnavailableView("No List Selected", systemImage: "shield.lefthalf.filled",
                                       description: Text("Select a blocklist to see its details."))
            }
        }
    }

    private func details(_ list: Blocklist) -> some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(list.name).font(.title3.weight(.semibold)).textSelection(.enabled)
                        Spacer(minLength: Theme.Spacing.s)
                        TagLabel(verbatim: list.statusTitle, tone: list.statusTone)
                    }
                    if !list.summary.isEmpty {
                        Text(list.localizedSummary).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Picker("Mode", selection: Binding(get: { list.status }, set: { model.setBlocklistStatus(list.id, $0) })) {
                    Text("Off").tag(BlocklistStatus.off)
                    Text("Report Only").tag(BlocklistStatus.reportOnly)
                    Text("Block").tag(BlocklistStatus.on)
                }
                if list.status == .reportOnly {
                    Button("Show Matches", systemImage: "list.bullet") { showsReport = true }
                }
            }

            Section("Details") {
                LabeledContent("Source") { Label(list.localizedSource, systemImage: list.sourceSymbol).labelStyle(.titleAndIcon) }
                LabeledContent("Location") { Text(list.location).font(.egMonoSmall).textSelection(.enabled).lineLimit(3).truncationMode(.middle) }
                LabeledContent("Contains", value: BlocklistKindsCache.kinds(for: list))
                LabeledContent("Entries", value: Formatting.count(list.entryCount)).tabularNumbers()
                LabeledContent("Blocked today", value: Formatting.count(list.blockedToday)).tabularNumbers()
                LabeledContent(list.remoteURL == nil ? (list.isBuiltIn ? "Last updated" : "Last imported") : "Last changed") {
                    Text(list.updatedAt.formatted(date: .abbreviated, time: .shortened)).tabularNumbers()
                }
                if list.remoteURL != nil {
                    LabeledContent("Last downloaded") {
                        Text(list.checkedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? String(localized: "Never")).tabularNumbers()
                    }
                }
                if let skipped = list.skippedLines, skipped > 0 {
                    LabeledContent("Lines skipped", value: Formatting.count(skipped)).tabularNumbers()
                        .help("Lines that are not a domain, address or range. Egron ignores them.")
                }
                LabeledContent("Used by", value: model.profileSummary(for: list))
            }

            if let error = list.lastError {
                Section("Last Download") {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.attention)
                    if list.isEnabled {
                        Text("Egron keeps blocking with the entries it downloaded before, and tries again within the hour.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }

            entriesSection(list)
            exceptionsSection(list)

            Section {
                if list.importedFileURL != nil {
                    Button("Reveal Source File in Finder", systemImage: "folder") { BlocklistFiles.reveal(list, model: model) }
                }
                if list.remoteURL != nil {
                    let busy = model.refreshingBlocklistIDs.contains(list.id)
                    Button(busy ? "Updating…" : "Update Now", systemImage: "arrow.clockwise") { model.refreshBlocklistReportingErrors(list.id) }
                        .disabled(busy)
                }
                Button("Export Entries…", systemImage: "square.and.arrow.up") { BlocklistFiles.exportEntries(of: list, model: model) }
                    .disabled(list.entries.isEmpty)
                if !list.isBuiltIn && list.ruleGroupID == nil {
                    Button("Remove List…", systemImage: "trash", role: .destructive) { onRemove(list.id) }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showsReport) { BlocklistReportSheet(list: list) }
        .sheet(isPresented: $showsEntries) { BlocklistEntriesSheet(listID: list.id) }
    }

    @ViewBuilder private func entriesSection(_ list: Blocklist) -> some View {
        Section {
            if list.entries.isEmpty {
                Text("This list has no entries.").foregroundStyle(.secondary)
            } else {
                ForEach(Array(list.entries.prefix(Self.previewCount)), id: \.value) { entry in
                    HStack {
                        Text(entry.value).font(.egMonoSmall).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer(minLength: Theme.Spacing.s)
                        TagLabel(verbatim: entry.kind.localizedTitle)
                    }
                }
                if list.entries.count > Self.previewCount {
                    Button("Browse All Entries…") { showsEntries = true }
                }
            }
        } header: {
            HStack {
                Text("Entries")
                Spacer()
                if !list.entries.isEmpty {
                    Text("\(min(Self.previewCount, list.entries.count)) of \(list.entries.count) shown", comment: "How many rows a filtered table shows.")
                        .font(.caption).tabularNumbers()
                }
            }
        }
    }

    @ViewBuilder private func exceptionsSection(_ list: Blocklist) -> some View {
        let rules = model.exceptions(for: list)
        Section("Exceptions") {
            if rules.isEmpty {
                Text("No exceptions. To allow one address this list blocks, check it above and choose Allow Exception.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(rules) { rule in
                    HStack {
                        RuleBadge(action: rule.action)
                        Text(model.ruleTitle(rule)).lineLimit(2)
                            .foregroundStyle(rule.isEnabled ? .primary : .secondary)
                        Spacer(minLength: Theme.Spacing.s)
                        Button { model.selectedRuleID = rule.id; model.navigate(to: .rules) } label: {
                            Image(systemName: "arrow.right.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Show rule in Rules")
                        .help("Show this rule in Rules")
                    }
                }
            }
        }
    }
}

struct BlocklistEntriesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let listID: UUID
    @State private var filter = ""

    private static let limit = 500

    var body: some View {
        let list = model.blocklists.first { $0.id == listID }
        let needle = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let entries = list?.entries ?? []
        let shown = Array(entries.lazy.filter { needle.isEmpty || $0.value.contains(needle) }.prefix(Self.limit))

        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text(list?.name ?? String(localized: "Entries")).font(.headline)
                    Text(needle.isEmpty ? String(localized: "\(shown.count) of \(entries.count) shown", comment: "How many rows a filtered table shows.")
                         : shown.count == Self.limit ? String(localized: "First \(shown.count) matching entries")
                         : String(localized: "\(shown.count) matching entries"))
                        .font(.caption).foregroundStyle(.secondary).tabularNumbers()
                }
                Spacer()
                TextField("Filter entries", text: $filter)
                    .textFieldStyle(.roundedBorder).frame(width: 220)
                    .accessibilityLabel("Filter entries")
            }
            .padding(Theme.Spacing.l)
            Divider()
            List(shown, id: \.value) { entry in
                HStack {
                    Text(entry.value).font(.egMonoSmall).textSelection(.enabled)
                    Spacer()
                    TagLabel(verbatim: entry.kind.localizedTitle)
                }
            }
            .overlay { if shown.isEmpty { ContentUnavailableView.search(text: filter) } }
            Divider()
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
                .padding(Theme.Spacing.m)
        }
        .frame(width: 520, height: 520)
    }
}

#Preview("Inspector, nothing selected") {
    BlocklistInspector(listID: nil, onRemove: { _ in }).environment(AppModel.preview).frame(width: 340, height: 500)
}
