import SwiftUI
import EgronCore

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Filter Status") {
                LabeledContent {
                    Text(model.statusSubtitle).foregroundStyle(.secondary)
                } label: {
                    HStack(spacing: Theme.Spacing.s) {
                        LiveDot(isLive: model.status.isLive, color: model.status.isFiltering ? Theme.allowed : Theme.attention)
                        Text(model.status.localizedText)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Section("App") {
                LanguagePicker()
                Toggle("Open Egron at login", isOn: model.setting(\.launchAtLogin))
                if model.loginItemStatus == .requiresApproval {
                    LabeledContent("Approval needed") {
                        Button("Open Login Items…") { model.openLoginItemSettings() }
                    }
                }
                Toggle("Show Dock icon", isOn: model.setting(\.showDockIcon))
                    .disabled(!model.settings.showMenuBarIcon)
                    .help("With the menu bar icon hidden, the Dock icon always shows. It also shows while an Egron window is open.")
                Toggle("Ask before quitting", isOn: model.setting(\.askBeforeQuitting))
                Button("Open Setup Assistant…") { model.showOnboarding() }
                CommandLineToolInstaller()
                if model.uninstaller != nil { Button("Uninstall Egron…") { model.uninstall() } }
            }
            menuBarSection
            if let updater = model.softwareUpdater { updatesSection(updater) }
            aboutSection
        }
        .formStyle(.grouped)
        .onAppear { model.syncLoginItem() }
    }

    private var menuBarSection: some View {
        let s = model.settings
        return Section("Menu Bar") {
            Toggle("Show menu bar icon", isOn: model.setting(\.showMenuBarIcon))
            Picker("Show", selection: model.setting(\.showNetworkSpeed)) {
                Text("Icon").tag(false)
                Text("Details").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(!s.showMenuBarIcon)
            if s.showMenuBarIcon {
                LabeledContent("Preview") {
                    MenuBarIcon()
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            MenuBarDetailOptions()
                .disabled(!s.showMenuBarIcon || !s.showNetworkSpeed)
        }
    }

    private func updatesSection(_ updater: any SoftwareUpdater) -> some View {
        Section {
            Toggle("Check for updates automatically", isOn: Binding(get: { updater.automaticallyChecksForUpdates },
                                                                    set: { updater.automaticallyChecksForUpdates = $0 }))
            LabeledContent {
                Button("Check Now") { updater.checkForUpdates() }.disabled(!updater.canCheckForUpdates)
            } label: {
                Text("Software update")
                Text(updater.lastUpdateCheckDate.map { String(localized: "Last checked \($0.formatted(.relative(presentation: .named)))", comment: "The value is a relative time: “Last checked 2 hours ago”.") } ?? String(localized: "Never checked"))
            }
        } header: {
            Text("Updates")
        }
    }

    private var aboutSection: some View {
        Section("About") {
            HStack(spacing: Theme.Spacing.l) {
                EgronAppIcon(size: 56)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Egron").font(.title3.weight(.semibold))
                    Text("Egress controller for macOS").foregroundStyle(.secondary)
                    Text(versionText).font(.caption).foregroundStyle(.secondary).tabularNumbers()
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, Theme.Spacing.xs)
            .accessibilityElement(children: .combine)
            LabeledContent("IP locations and networks") {
                Link("DB-IP (CC BY 4.0)", destination: URL(string: "https://db-ip.com")!)
            }
        }
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        switch (version, build) {
        case let (v?, b?) where v != b: return String(localized: "Version \(v) (\(b))")
        case let (v?, _): return String(localized: "Version \(v)")
        case let (_, b?): return String(localized: "Build \(b)")
        default: return String(localized: "Development build")
        }
    }
}

private struct LanguagePicker: View {
    @State private var selection: String?
    @State private var showRestartNotice = false

    private static let languages = Bundle.main.localizations.filter { $0 != "Base" }.sorted()

    var body: some View {
        if Self.languages.count > 1 {
            Picker("Language", selection: Binding(get: { selection }, set: select)) {
                Text("System Default").tag(nil as String?)
                ForEach(Self.languages, id: \.self) { code in
                    let locale = Locale(identifier: code)
                    Text(verbatim: locale.localizedString(forIdentifier: code) ?? code).tag(code as String?)
                }
            }
            .onAppear {
                // Read only the app override. The merged defaults also include the Mac's preferred languages.
                guard let id = Bundle.main.bundleIdentifier else { return }
                let domain = UserDefaults.standard.persistentDomain(forName: id)
                let preferred = domain?["AppleLanguages"] as? [String]
                selection = preferred?.first.flatMap { language in
                    Bundle.preferredLocalizations(from: Self.languages, forPreferences: [language]).first
                }
            }
            .alert("Quit and reopen Egron to apply the new language.", isPresented: $showRestartNotice) {
                Button("OK", role: .cancel) {}
            }
        }
    }

    private func select(_ language: String?) {
        guard language != selection else { return }
        selection = language
        if let language {
            UserDefaults.standard.set([language], forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
        showRestartNotice = true
    }
}
