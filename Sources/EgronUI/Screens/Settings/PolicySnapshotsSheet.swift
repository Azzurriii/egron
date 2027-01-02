import SwiftUI
import EgronCore

struct PolicySnapshotsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var snapshots: [PolicySnapshotInfo] = []
    @State private var name = ""
    @State private var selection: String?
    @State private var restoring = false
    @State private var deleting = false
    @State private var busy = false
    @State private var notice: SettingsNotice?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("Firewall Snapshots").font(.title2.bold())
            HStack {
                TextField("Name", text: $name)
                Button("Save Snapshot") {
                    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    run {
                        model.saveRecoveryPoint(name: title)
                        name = ""
                    }
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Table(snapshots, selection: $selection) {
                TableColumn("Name") { Text($0.name ?? String(localized: "Automatic Snapshot")) }
                TableColumn("Created") { Text($0.created.formatted(date: .abbreviated, time: .standard)) }
                TableColumn("Rules") { Text(Formatting.count($0.rules)) }.width(70)
            }
            HStack {
                Button("Restore") { restoring = true }.disabled(selection == nil)
                Button("Delete", role: .destructive) { deleting = true }.disabled(selection == nil)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding()
        .frame(width: 640, height: 420)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .onAppear { run {} }
        .settingsNotice($notice)
        .confirmationDialog("Restore this snapshot?", isPresented: $restoring, titleVisibility: .visible, presenting: selection) { id in
            Button("Restore", role: .destructive) { run { try await model.restoreSnapshot(id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Egron saves the current policy, then replaces rules, groups, profiles, blocklists, subscriptions and mode. Session rules are removed.")
        }
        .confirmationDialog("Delete this snapshot?", isPresented: $deleting, titleVisibility: .visible, presenting: selection) { id in
            Button("Delete", role: .destructive) { run { try await model.deleteSnapshot(id) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await action()
                snapshots = try await model.snapshots()
                selection = nil
            } catch {
                notice = SettingsNotice(title: String(localized: "Firewall Snapshots"), message: error.localizedText)
            }
        }
    }
}
