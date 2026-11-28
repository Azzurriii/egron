import SwiftUI
import EgronCore

/// Profiles: a list of profiles on the left, the selected profile's settings on the right.
struct ProfilesScreen: View {
    @Environment(AppModel.self) private var model
    @State private var deletionTarget: UUID?
    @State private var renameRequest: UUID?

    var body: some View {
        content
            .navigationTitle(Route.profiles.title)
            .navigationSubtitle(subtitle)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button(action: newProfile) { Label("New Profile", systemImage: "plus") }
                        .help("New Profile")
                    Button { if let id = model.selectedProfileID { duplicate(id) } } label: {
                        Label("Duplicate", systemImage: "plus.square.on.square")
                    }
                    .keyboardShortcut("d", modifiers: .command)
                    .disabled(selectedProfile == nil)
                    .help("Duplicate Profile")
                    Button { if let p = selectedProfile { requestDelete(p) } } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .disabled(selectedProfile.map { model.deletionBlocker(for: $0) != nil } ?? true)
                    .help(selectedProfile.flatMap { model.deletionBlocker(for: $0) } ?? "Delete Profile…")
                }
            }
            .confirmationDialog(deletionTitle, isPresented: isConfirmingDelete, titleVisibility: .visible) {
                Button("Delete Profile", role: .destructive) { confirmDelete() }
                Button("Cancel", role: .cancel) { deletionTarget = nil }
            } message: {
                Text("This removes the profile and its automatic-switching settings. Rules, groups and blocklists are kept.")
            }
            .onAppear(perform: normalizeSelection)
            .onChange(of: model.profiles.map(\.id)) { normalizeSelection() }
    }

    // MARK: Layout

    @ViewBuilder private var content: some View {
        if model.profiles.isEmpty {
            ContentUnavailableView {
                Label("No Profiles", systemImage: Route.profiles.symbolName)
            } description: {
                Text("A profile decides which rule groups and blocklists apply, and can switch on automatically for a network.")
            } actions: {
                Button("New Profile", action: newProfile)
            }
        } else {
            HSplitView {
                profileList
                    .frame(minWidth: 240, idealWidth: 290, maxWidth: 380)
                detail
                    .frame(minWidth: 420, maxWidth: .infinity)
            }
        }
    }

    private var profileList: some View {
        @Bindable var model = model
        return List(selection: $model.selectedProfileID) {
            ForEach(model.profiles) { profile in
                ProfileRow(profile: profile, isActive: profile.id == model.activeProfileID)
                    .tag(profile.id)
            }
        }
        .listStyle(.inset)
        .onDeleteCommand { if let p = selectedProfile { requestDelete(p) } }
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first, let profile = model.profiles.first(where: { $0.id == id }) {
                if profile.id != model.activeProfileID {
                    Button("Activate", systemImage: "checkmark.circle") { model.switchProfile(profile.id) }
                }
                Button("Rename", systemImage: "pencil") { rename(profile.id) }
                Button("Duplicate", systemImage: "plus.square.on.square") { duplicate(profile.id) }
                Divider()
                Button("Delete…", systemImage: "trash", role: .destructive) { requestDelete(profile) }
                    .disabled(model.deletionBlocker(for: profile) != nil)
            } else {
                Button("New Profile", systemImage: "plus", action: newProfile)
            }
        }
        .accessibilityLabel("Profiles")
    }

    @ViewBuilder private var detail: some View {
        if let profile = selectedProfile {
            ProfileDetailView(profileID: profile.id, renameRequest: $renameRequest)
                .id(profile.id)
        } else {
            ContentUnavailableView("Select a Profile", systemImage: Route.profiles.symbolName,
                                   description: Text("Choose a profile to change its rules, blocklists and automatic switching."))
        }
    }

    // MARK: State

    private var selectedProfile: Profile? { model.profiles.first { $0.id == model.selectedProfileID } }

    private var subtitle: String {
        let count = "\(model.profiles.count) \(model.profiles.count == 1 ? "profile" : "profiles")"
        return count + (model.settings.switchProfilesAutomatically ? ", switching automatically by network" : ", automatic switching is off")
    }

    private var deletionTitle: String {
        guard let id = deletionTarget, let p = model.profiles.first(where: { $0.id == id }) else { return "Delete this profile?" }
        return "Delete “\(p.name)”?"
    }

    private var isConfirmingDelete: Binding<Bool> {
        Binding(get: { deletionTarget != nil }, set: { if !$0 { deletionTarget = nil } })
    }

    /// Keeps a valid profile selected: the stored selection, else the active profile, else the first one.
    private func normalizeSelection() {
        if let id = model.selectedProfileID, model.profiles.contains(where: { $0.id == id }) { return }
        model.selectedProfileID = model.activeProfileID.flatMap { id in model.profiles.first { $0.id == id }?.id } ?? model.profiles.first?.id
    }

    // MARK: Actions

    private func newProfile() {
        guard model.requirePro(.profiles) else { return }
        let existing = Set(model.profiles.map(\.name))
        var name = "New Profile"
        var n = 2
        while existing.contains(name) { name = "New Profile \(n)"; n += 1 }
        let profile = model.addProfile(name: name)
        model.selectedProfileID = profile.id
        renameRequest = profile.id
    }

    private func duplicate(_ id: UUID) {
        guard model.requirePro(.profiles) else { return }
        guard let copy = model.duplicateProfile(id) else { return }
        model.selectedProfileID = copy.id
        renameRequest = copy.id
    }

    private func rename(_ id: UUID) {
        model.selectedProfileID = id
        renameRequest = id
    }

    private func requestDelete(_ profile: Profile) {
        if let reason = model.deletionBlocker(for: profile) {
            model.lastError = ModelError(title: "Can’t Delete “\(profile.name)”", message: reason)
        } else {
            deletionTarget = profile.id
        }
    }

    private func confirmDelete() {
        guard let id = deletionTarget else { return }
        deletionTarget = nil
        let ids = model.profiles.map(\.id)
        let neighbour = ids.firstIndex(of: id).flatMap { i in ids.indices.contains(i + 1) ? ids[i + 1] : (i > 0 ? ids[i - 1] : nil) }
        if model.deleteProfile(id) {
            if model.selectedProfileID == id { model.selectedProfileID = neighbour }
        } else if let profile = model.profiles.first(where: { $0.id == id }) {
            model.lastError = ModelError(title: "Can’t Delete “\(profile.name)”",
                                         message: model.deletionBlocker(for: profile) ?? "The profile could not be deleted.")
        }
    }
}

/// One row of the profile list.
private struct ProfileRow: View {
    let profile: Profile
    let isActive: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            ProfileIconTile(symbol: profile.symbolName, size: 32)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                HStack(spacing: Theme.Spacing.xs + 2) {
                    Text(profile.name).fontWeight(.medium).lineLimit(1)
                    if isActive { TagLabel("Active", tone: .success) }
                }
                Text(profile.subtitle)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, Theme.Spacing.xs)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(profile.name)\(isActive ? ", active" : ""). \(profile.subtitle)")
    }
}

#Preview("Profiles") { ProfilesScreen().environment(AppModel.preview).frame(width: 1000, height: 700) }
