import SwiftUI
import AppKit
import UniformTypeIdentifiers
import EgronCore

struct SettingsScreen: View {
    @Environment(AppModel.self) private var model

    @State private var notice: SettingsNotice?
    @State private var confirmClearHistory = false
    @State private var pendingImport: Data?
    @State private var upgrade: ProFeature?
    @State private var confirmRemoveLicense = false

    var body: some View {
        Form {
            filterSection
            if model.licensingEnabled { licenseSection }
            generalSection
            alertsSection
            incomingSection
            monitoringSection
            locationsSection
            historySection
            rulesSection
            if let updater = model.softwareUpdater { updatesSection(updater) }
            aboutSection
        }
        .formStyle(.grouped)
        .navigationTitle(Route.settings.title)
        .onAppear { model.syncLoginItem() }
        .alert(notice?.title ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } }), presenting: notice) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0.message) }
        .confirmationDialog("Clear all history?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { model.clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes the recorded connections and traffic statistics, and resets the match counts of your rules. Rules, profiles and blocklists are kept. This can’t be undone.")
        }
        .sheet(item: $upgrade) { ProUpgradeSheet(feature: $0) }
        .confirmationDialog("Couldn’t reach Polar", isPresented: $confirmRemoveLicense, titleVisibility: .visible) {
            Button("Remove from This Mac", role: .destructive) { removeLicenseLocally() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Egron can remove the license from this Mac now, but its device slot stays in use until you free it in Polar’s customer portal.")
        }
        .confirmationDialog("Import rules", isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }), titleVisibility: .visible) {
            Button("Merge with My Rules") { runImport(.merge) }
            Button("Replace All Rules", role: .destructive) { runImport(.replace) }
            Button("Cancel", role: .cancel) { pendingImport = nil }
        } message: {
            Text("Merge adds the rules and groups that are not there yet and keeps everything else. Replace deletes your current rules and groups first. This can’t be undone.")
        }
    }

    // MARK: - Filter status

    private var filterSection: some View {
        Section("Filter Status") {
            LabeledContent {
                Text(model.statusSubtitle).foregroundStyle(.secondary)
            } label: {
                HStack(spacing: Theme.Spacing.s) {
                    LiveDot(isLive: model.status.isLive, color: model.status.isFiltering ? Theme.allowed : Theme.attention)
                    Text(model.status.text)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - Egron Pro

    private var licenseSection: some View {
        Section {
            if let record = model.license.record {
                LabeledContent("Egron Pro") {
                    Text("Active on this Mac").foregroundStyle(Theme.allowed)
                }
                LabeledContent("License key") { Text(record.displayKey).font(.egMonoSmall).foregroundStyle(.secondary).textSelection(.enabled) }
                if let email = record.customerEmail {
                    LabeledContent("Licensed to") { Text(email).foregroundStyle(.secondary).textSelection(.enabled) }
                }
                LabeledContent("This Mac") { Text(record.deviceLabel).foregroundStyle(.secondary) }
                LabeledContent("Manage devices and receipts") {
                    HStack {
                        Button("Customer Portal…") { NSWorkspace.shared.open(EgronStore.customerPortalURL) }
                        Button("Deactivate", role: .destructive) { deactivateLicense() }.disabled(model.licenseBusy)
                    }
                }
            } else {
                LabeledContent("Egron Pro") {
                    Button("Buy Egron Pro…") { NSWorkspace.shared.open(EgronStore.checkoutURL) }
                }
                LicenseKeyForm()
            }
        } header: {
            Text("Egron Pro")
        } footer: {
            if model.license.record != nil {
                Text("Deactivating frees this Mac’s slot so you can use the key on another Mac. Egron contacts Polar (api.polar.sh) only to activate and check the license.")
            } else {
                Text("Monitoring, alerts, rules and blocking, rule groups, Tidy Up and 12 months of traffic history are free. Egron Pro adds profiles, blocklists, traffic export, application groups and rules import and export. One purchase, up to 5 Macs.")
            }
        }
    }

    private func allowed(_ feature: ProFeature) -> Bool {
        if model.isPro { return true }
        upgrade = feature
        return false
    }

    private func deactivateLicense() {
        Task {
            do { try await model.deactivateLicense() }
            catch let error as LicenseError where error.isTransient { confirmRemoveLicense = true }
            catch { notice = SettingsNotice(title: "Couldn’t deactivate the license", message: error.localizedDescription) }
        }
    }

    private func removeLicenseLocally() {
        do { try model.removeLicenseFromThisMac() }
        catch { notice = SettingsNotice(title: "Couldn’t remove the license", message: error.localizedDescription) }
    }

    // MARK: - General

    private var generalSection: some View {
        Section {
            Picker("When no rule matches", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                ForEach(OperatingMode.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Filter connections", isOn: Binding(get: { model.filterEnabled }, set: { model.setFilterEnabled($0) }))
            Toggle("Switch profiles automatically", isOn: setting(\.switchProfilesAutomatically))
            Toggle("Show menu bar icon", isOn: setting(\.showMenuBarIcon))
            Toggle("Open Egron at login", isOn: setting(\.launchAtLogin))
            if model.loginItemStatus == .requiresApproval {
                LabeledContent("Approval needed") {
                    Button("Open Login Items…") { model.openLoginItemSettings() }
                }
            }
        } header: {
            Text("General")
        } footer: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(model.mode.summary)
                Text("Turning the filter off allows everything.")
            }
        }
    }

    // MARK: - Alerts

    private var alertsSection: some View {
        Section {
            Toggle("Show an alert for new connections", isOn: setting(\.showAlerts))
            if !model.settings.showAlerts {
                Text("With alerts off, Alert Mode lets connections without a rule through instead of asking.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Play a sound when an alert appears", isOn: setting(\.playAlertSound)).disabled(!model.settings.showAlerts)
            Picker("Allow and Deny apply to", selection: setting(\.defaultAlertScope)) {
                ForEach(AlertDecision.ServerScope.allCases, id: \.self) { Text(Self.title($0)).tag($0) }
            }
            Picker("Allow and Deny are remembered", selection: rememberBinding) {
                ForEach([AlertDecision.Remember.untilQuit, .forever], id: \.self) { Text($0.title).tag($0) }
            }
        } header: {
            Text("Alerts")
        } footer: {
            Text("Alerts appear only in Alert mode, for connections that no rule decides. “More Options…” in an alert changes the scope and duration for that connection.")
        }
    }

    private static func title(_ scope: AlertDecision.ServerScope) -> String {
        switch scope { case .host: "This server"; case .domain: "The whole domain"; case .any: "Any server" }
    }

    /// Alerts never remember “Once” through the quick buttons, so it is not offered; a stored `.once` reads as Forever.
    private var rememberBinding: Binding<AlertDecision.Remember> {
        Binding(get: { model.settings.defaultAlertRemember == .once ? .forever : model.settings.defaultAlertRemember },
                set: { value in model.updateSettings { $0.defaultAlertRemember = value } })
    }

    // MARK: - History & privacy

    private var historySection: some View {
        Section {
            Picker("Keep connection history for", selection: setting(\.historyRetentionDays)) {
                ForEach(retentionOptions, id: \.self) { Text(Self.retentionTitle($0)).tag($0) }
            }
            LabeledContent("Clear recorded connections and traffic") {
                Button("Clear History…", role: .destructive) { confirmClearHistory = true }
            }
            LabeledContent("Data folder") {
                Button("Reveal in Finder") { revealDataFolder() }
            }
        } header: {
            Text("History & Privacy")
        } footer: {
            Text("Rules, profiles and history are stored in ~/Library/Application Support/Egron.")
        }
    }

    // MARK: - Incoming

    private var incomingSection: some View {
        Section {
            Toggle("Allow incoming connections from the local network", isOn: setting(\.allowIncomingFromLocalNetwork))
        } header: {
            Text("Incoming Connections")
        } footer: {
            Text("Applies when no rule matches, before the profile's default for incoming connections. The local network covers private addresses, your own subnets, Bonjour and broadcast, so devices such as printers, AirPlay speakers and your iPhone keep working. On public Wi-Fi it also includes everyone else on that network. Your own rules always come first.")
        }
    }

    // MARK: - Monitoring

    private var monitoringSection: some View {
        Section {
            Toggle("Look up host names for addresses", isOn: setting(\.resolveHostNames))
        } header: {
            Text("Monitoring")
        } footer: {
            Text("Only used without the filter extension, which sees names directly. Egron asks your DNS server for the name of each new address, so that server can see which addresses you connect to.")
        }
    }

    // MARK: - Locations

    private var locationsSection: some View {
        Section {
            Toggle("Show approximate locations", isOn: setting(\.showLocations))
            LabeledContent("Location database") {
                Text(model.geoDatabaseDescription ?? "None loaded").foregroundStyle(.secondary)
            }
            if model.canDownloadCityDatabase {
                LabeledContent {
                    HStack(spacing: Theme.Spacing.s) {
                        CityDatabaseActions()
                        if model.hasDownloadedCityDatabase && !model.isDownloadingCityDatabase {
                            Button("Remove") { model.removeCityDatabase() }
                        }
                    }
                } label: {
                    Text("City database")
                    Text(cityDatabaseStatus)
                }
                Toggle(isOn: setting(\.updateCityDatabaseMonthly)) {
                    Text("Update the city database monthly")
                    Text("When a new month’s release is out, Egron downloads it in the background.")
                }
                .disabled(!model.hasDownloadedCityDatabase)
            }
            LabeledContent("Your own database") {
                Button("Reveal in Finder") { model.revealGeoIPFolder() }
            }
        } header: {
            Text("Locations")
        } footer: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("The city database is DB-IP City Lite (about 60 MB) from \(CityDatabase.host). Egron contacts it only when you download or update it; every lookup stays on this Mac.")
                Text("To use another city-level .mmdb file (such as GeoLite2 City), put it in ~/Library/Application Support/Egron/GeoIP. The newest city database there is used.")
                Text("IP geolocation by DB-IP (CC BY 4.0)")
                Text("Map outlines: Natural Earth (public domain)")
            }
        }
    }

    private var cityDatabaseStatus: String {
        if case .failed(let reason) = model.cityDatabaseActivity { return reason }
        if let reason = model.cityDatabaseUpdateError, model.settings.updateCityDatabaseMonthly { return "Monthly update failed: \(reason)" }
        guard let db = model.geoDatabase, db.isDownloaded else {
            return model.geoDatabase?.isCityLevel == true ? "Using your own city database" : "Not downloaded, locations are by country"
        }
        return "Downloaded, \(db.buildDate.formatted(.dateTime.month(.wide).year())) release"
    }

    private var retentionOptions: [Int] {
        let base = [7, 30, 90, 180, 365]
        let current = model.settings.historyRetentionDays
        return base.contains(current) ? base : (base + [current]).sorted()
    }

    private static func retentionTitle(_ days: Int) -> String {
        switch days {
        case 365: "1 year"
        case 180: "6 months"
        default: "\(days) \(days == 1 ? "day" : "days")"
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
            notice = SettingsNotice(title: "Nothing to reveal yet", message: "Egron has not saved any data on this Mac yet.")
        }
    }

    // MARK: - Rules import / export

    private var rulesSection: some View {
        Section {
            LabeledContent("\(model.rules.count) \(model.rules.count == 1 ? "rule" : "rules") in \(model.groups.count) \(model.groups.count == 1 ? "group" : "groups")") {
                HStack {
                    ProBadge()
                    Button("Export…") { if allowed(.rulesTransfer) { exportRules() } }
                    Button("Import…") { if allowed(.rulesTransfer) { chooseImportFile() } }
                }
            }
        } header: {
            Text("Rules")
        } footer: {
            Text("Rules that last only until an app quits or the Mac restarts are not exported.")
        }
    }

    private func exportRules() {
        let panel = NSSavePanel()
        panel.title = "Export Rules"
        panel.nameFieldStringValue = "Egron Rules.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.exportRulesJSON().write(to: url, options: .atomic)
        } catch {
            notice = SettingsNotice(title: "Couldn’t export the rules", message: error.localizedDescription)
        }
    }

    private func chooseImportFile() {
        let panel = NSOpenPanel()
        panel.title = "Import Rules"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { pendingImport = try Data(contentsOf: url) }
        catch { notice = SettingsNotice(title: "Couldn’t read the file", message: error.localizedDescription) }
    }

    private func runImport(_ mode: RulesImportMode) {
        guard let data = pendingImport else { return }
        pendingImport = nil
        do {
            let s = try model.importRules(from: data, mode: mode)
            var text = "Added \(s.addedRules) \(s.addedRules == 1 ? "rule" : "rules")"
            if s.addedGroups > 0 { text += " and \(s.addedGroups) \(s.addedGroups == 1 ? "group" : "groups")" }
            text += "."
            if s.skippedRules > 0 { text += " Skipped \(s.skippedRules) that you already have." }
            notice = SettingsNotice(title: "Import finished", message: text)
        } catch {
            notice = SettingsNotice(title: "Couldn’t import the rules", message: "Nothing was changed. \(error.localizedDescription)")
        }
    }

    // MARK: - Updates

    private func updatesSection(_ updater: any SoftwareUpdater) -> some View {
        Section {
            Toggle("Check for updates automatically", isOn: Binding(get: { updater.automaticallyChecksForUpdates },
                                                                    set: { updater.automaticallyChecksForUpdates = $0 }))
            LabeledContent {
                Button("Check Now") { updater.checkForUpdates() }.disabled(!updater.canCheckForUpdates)
            } label: {
                Text("Software update")
                Text(updater.lastUpdateCheckDate.map { "Last checked \($0.formatted(.relative(presentation: .named)))" } ?? "Never checked")
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Egron looks for a new release on github.com about once a day, and downloads it from release-assets.githubusercontent.com. An update is installed only if it is signed with Egron’s update key.")
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section("About") {
            HStack(spacing: Theme.Spacing.l) {
                EgronMarkView(height: 34, style: Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Egron").font(.title3.weight(.semibold))
                    Text("Egress controller for macOS").foregroundStyle(.secondary)
                    Text(versionText).font(.caption).foregroundStyle(.secondary).tabularNumbers()
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, Theme.Spacing.xs)
            .accessibilityElement(children: .combine)
        }
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        switch (version, build) {
        case let (v?, b?) where v != b: return "Version \(v) (\(b))"
        case let (v?, _): return "Version \(v)"
        case let (_, b?): return "Build \(b)"
        default: return "Development build"
        }
    }

    // MARK: - Bindings

    private func setting<V>(_ keyPath: WritableKeyPath<AppSettings, V>) -> Binding<V> {
        Binding(get: { model.settings[keyPath: keyPath] }, set: { v in model.updateSettings { $0[keyPath: keyPath] = v } })
    }
}

struct SettingsNotice: Identifiable, Hashable {
    var id = UUID()
    var title: String
    var message: String
}

#Preview("Settings") { SettingsScreen().environment(AppModel.preview).frame(width: 600, height: 560) }
