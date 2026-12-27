import SwiftUI
import EgronCore

struct ApplicationGroupsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: UUID?
    @State private var pendingDelete: AppGroup?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar.frame(width: 210)
                Divider()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(Theme.Spacing.m)
        }
        .frame(width: 640, height: 440)
        .onAppear { if selectedID == nil { selectedID = model.appGroups.first?.id } }
        .confirmationDialog(pendingDelete.map { String(localized: "Delete the group “\($0.name)”?") } ?? "", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { group in
            let n = model.rules(targeting: group).count
            Button(n == 0 ? String(localized: "Delete Group") : (n == 1 ? String(localized: "Delete Group and 1 Rule") : String(localized: "Delete Group and \(n) Rules")), role: .destructive) { delete(group) }
            Button("Cancel", role: .cancel) {}
        } message: { group in
            Text(deleteMessage(group))
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            List(model.appGroups, selection: $selectedID) { group in
                HStack {
                    Label(group.name, systemImage: "square.stack.3d.up")
                    Spacer()
                    Text("\(group.members.count)").foregroundStyle(.secondary).tabularNumbers()
                }
                .tag(group.id)
            }
            .overlay {
                if model.appGroups.isEmpty {
                    EmptyState("No Groups", systemImage: "square.stack.3d.up", message: "Create a group to cover several applications with one rule.")
                }
            }
            Divider()
            HStack(spacing: Theme.Spacing.xs) {
                Button { selectedID = model.addAppGroup(name: newGroupName()).id } label: { Image(systemName: "plus") }
                    .disabled(!model.isPro)
                    .help(model.isPro ? "New Group" : "Application groups need Egron Pro").accessibilityLabel("New group")
                Button {
                    pendingDelete = model.appGroups.first { $0.id == selectedID }
                } label: { Image(systemName: "minus") }
                    .help(String(localized: "Delete Group")).accessibilityLabel("Delete selected group")
                    .disabled(selectedID == nil)
                if !model.isPro {
                    ProBadge()
                    Button("Learn More…") {
                        dismiss()
                        DispatchQueue.main.async { model.proPrompt = .appGroups }
                    }
                    .buttonStyle(.link)
                    .help("Application groups need Egron Pro")
                }
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(Theme.Spacing.s)
        }
    }

    private func newGroupName() -> String {
        let names = Set(model.appGroups.map(\.name))
        if !names.contains("New Group") { return "New Group" }
        var n = 2
        while names.contains("New Group \(n)") { n += 1 }
        return "New Group \(n)"
    }

    @ViewBuilder private var detail: some View {
        if let group = model.appGroups.first(where: { $0.id == selectedID }) {
            GroupDetail(group: group)
                .id(group.id)
        } else {
            EmptyState("No Group Selected", systemImage: "square.stack.3d.up", message: "Select a group to rename it or change its applications.")
        }
    }

    private func deleteMessage(_ group: AppGroup) -> String {
        let n = model.rules(targeting: group).count
        return n == 0
            ? "The applications in it are not affected."
            : (n == 1
                ? String(localized: "1 rule targets this group and can’t match anything without it, so it is deleted with the group. The applications themselves are not affected.")
                : String(localized: "\(n) rules target this group and can’t match anything without it, so they are deleted with the group. The applications themselves are not affected."))
    }

    private func delete(_ group: AppGroup) {
        let index = model.appGroups.firstIndex { $0.id == group.id }
        guard model.deleteAppGroup(group.id, deletingRules: true) else { return }
        if selectedID == group.id {
            let remaining = model.appGroups
            selectedID = remaining.indices.contains(index ?? 0) ? remaining[index ?? 0].id : remaining.last?.id
        }
    }
}

private struct GroupDetail: View {
    @Environment(AppModel.self) private var model
    let group: AppGroup
    @State private var name: String
    @FocusState private var nameFocused: Bool

    init(group: AppGroup) {
        self.group = group
        _name = State(initialValue: group.name)
    }

    var body: some View {
        // Always edit the current stored value, not the snapshot the view was created with.
        let current = model.appGroups.first { $0.id == group.id } ?? group
        let candidates = model.applications().map(\.app).filter { !current.contains($0) }

        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            TextField("Group name", text: $name)
                .textFieldStyle(.roundedBorder)
                .font(.title3.weight(.semibold))
                .focused($nameFocused)
                .onSubmit { commitName() }
                .onChange(of: nameFocused) { if !nameFocused { commitName() } }
                .onDisappear { commitName() }

            HStack {
                Text("Applications").font(.egSectionTitle)
                Spacer()
                Menu {
                    if candidates.isEmpty {
                        Text("No other applications seen")
                    } else {
                        ForEach(candidates) { app in
                            Button { add(app) } label: { Text(app.name) }
                        }
                    }
                } label: {
                    Label("Add Application", systemImage: "plus")
                }
                .menuStyle(.button)
                .fixedSize()
                .disabled(candidates.isEmpty)
            }

            List {
                ForEach(current.members, id: \.self) { member in
                    HStack(spacing: Theme.Spacing.s) {
                        AppIconTile(ref: member, size: 22)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(member.name)
                            if let id = member.bundleID ?? member.path {
                                Text(id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Spacer()
                        Button { remove(member) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Remove from Group")
                            .accessibilityLabel(String(localized: "Remove \(member.name) from group"))
                    }
                }
            }
            .overlay {
                if current.members.isEmpty {
                    EmptyState("No Applications", systemImage: "square.grid.2x2", message: "Add applications that this group should cover.")
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous).strokeBorder(Theme.hairline.opacity(0.6)))
        }
        .padding(Theme.Spacing.l)
    }

    private func commitName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var g = model.appGroups.first(where: { $0.id == group.id }) else { return }
        if trimmed.isEmpty { name = g.name; return }
        guard trimmed != g.name else { return }
        g.name = trimmed
        model.updateAppGroup(g)
    }

    private func add(_ app: AppIdentity) {
        guard var g = model.appGroups.first(where: { $0.id == group.id }), !g.contains(app) else { return }
        g.members.append(app.ref())
        model.updateAppGroup(g)
    }

    private func remove(_ member: AppRef) {
        guard var g = model.appGroups.first(where: { $0.id == group.id }) else { return }
        g.members.removeAll { $0 == member }
        model.updateAppGroup(g)
    }
}

#Preview("Application Groups") { ApplicationGroupsSheet().environment(AppModel.preview) }
