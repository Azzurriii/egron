import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EgronCore

struct DataSettings: View {
    @Environment(AppModel.self) private var model

    @State private var notice: SettingsNotice?
    @State private var showSnapshots = false
    @State private var confirmClearHistory = false
    @State private var pendingImport: Data?
    @State private var upgrade: ProFeature?

    var body: some View {
        Form {
            Section("History") {
                Picker("Keep connection history for", selection: model.setting(\.historyRetentionDays)) {
                    ForEach(retentionOptions, id: \.self) { Text(Self.retentionTitle($0)).tag($0) }
                }
                LabeledContent("Clear recorded connections and traffic") {
                    Button("Clear History…", role: .destructive) { confirmClearHistory = true }
                }
                LabeledContent("Data folder") {
                    Button("Reveal in Finder") { revealDataFolder() }
                }
            }
            Section("Monitoring") {
                Toggle("Look up host names for addresses", isOn: model.setting(\.resolveHostNames))
            }
            Section {
                LabeledContent([String(localized: "\(model.rules.count) rules"), String(localized: "\(model.groups.count) groups")].commaJoined) {
                    HStack {
                        ProBadge()
                        Button("Export…") { if allowed(.rulesTransfer) { exportRules() } }
                        Button("Import…") { if allowed(.rulesTransfer) { chooseImportFile() } }
                    }
                }
                Button("Firewall Snapshots") { showSnapshots = true }
                    .disabled(!model.isLoaded || model.databaseError != nil)
            } header: {
                Text("Rules")
            }
        }
        .formStyle(.grouped)
        .settingsNotice($notice)
        .sheet(isPresented: $showSnapshots) { PolicySnapshotsSheet() }
        .sheet(item: $upgrade) { ProUpgradeSheet(feature: $0) }
        .confirmationDialog("Clear all history?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { model.clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes the recorded connections and traffic statistics, and resets the match counts of your rules. Rules, profiles and blocklists are kept. This can’t be undone.")
        }
        .confirmationDialog("Import Rules", isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }), titleVisibility: .visible) {
            Button("Merge with My Rules") { runImport(.merge) }
            Button("Replace All Rules", role: .destructive) { runImport(.replace) }
            Button("Cancel", role: .cancel) { pendingImport = nil }
        } message: {
            Text("Egron saves a firewall snapshot before replacing all rules.")
        }
    }

    private func allowed(_ feature: ProFeature) -> Bool {
        if model.isPro { return true }
        upgrade = feature
        return false
    }

    // MARK: - History

    private var retentionOptions: [Int] {
        let base = [7, 30, 90, 180, 365]
        let current = model.settings.historyRetentionDays
        return base.contains(current) ? base : (base + [current]).sorted()
    }

    private static func retentionTitle(_ days: Int) -> String {
        switch days {
        case 365: String(localized: "1 year")
        case 180: String(localized: "6 months")
        default: String(localized: "\(days) days")
        }
    }

    private func revealDataFolder() {
        let file = Store.defaultURL()
        let folder = file.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else if FileManager.default.fileExists(atPath: folder.path) {
            NSWorkspace.shared.open(folder)
        } else {
            notice = SettingsNotice(title: String(localized: "Nothing to reveal yet"), message: String(localized: "Egron has not saved any data on this Mac yet."))
        }
    }

    // MARK: - Rules import / export

    private func exportRules() {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Rules")
        panel.nameFieldStringValue = "Egron Rules.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.exportRulesJSON().write(to: url, options: .atomic)
        } catch {
            notice = SettingsNotice(title: String(localized: "Couldn’t export the rules"), message: error.localizedText)
        }
    }

    private func chooseImportFile() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Rules")
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { pendingImport = try Data(contentsOf: url) }
        catch { notice = SettingsNotice(title: String(localized: "Couldn’t read the file"), message: error.localizedText) }
    }

    private func runImport(_ mode: RulesImportMode) {
        guard let data = pendingImport else { return }
        pendingImport = nil
        do {
            let s = try model.importRules(from: data, mode: mode)
            notice = SettingsNotice(title: String(localized: "Import Finished"), message: s.localizedText)
        } catch {
            notice = SettingsNotice(title: String(localized: "Couldn’t import the rules"), message: [String(localized: "Nothing was changed."), error.localizedText].sentenceJoined)
        }
    }
}
