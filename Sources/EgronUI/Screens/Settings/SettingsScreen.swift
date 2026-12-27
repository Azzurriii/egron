import SwiftUI
import EgronCore

/// The ⌘, Settings window: one tab per area, each a grouped `Form`.
struct SettingsScreen: View {
    @Environment(AppModel.self) private var model
    @AppStorage("settings.tab") private var tab: SettingsTab = .general

    var body: some View {
        TabView(selection: $tab) {
            Tab(SettingsTab.general.title, systemImage: SettingsTab.general.symbolName, value: .general) { GeneralSettings() }
            Tab(SettingsTab.protection.title, systemImage: SettingsTab.protection.symbolName, value: .protection) { ProtectionSettings() }
            Tab(SettingsTab.alerts.title, systemImage: SettingsTab.alerts.symbolName, value: .alerts) { AlertsSettings() }
            Tab(SettingsTab.locations.title, systemImage: SettingsTab.locations.symbolName, value: .locations) { LocationsSettings() }
            Tab(SettingsTab.data.title, systemImage: SettingsTab.data.symbolName, value: .data) { DataSettings() }
            if model.licensingEnabled {
                Tab(SettingsTab.pro.title, systemImage: SettingsTab.pro.symbolName, value: .pro) { ProSettings() }
            }
        }
        .onAppear {
            if tab == .pro && !model.licensingEnabled { tab = .general }
        }
    }
}

enum SettingsTab: String, CaseIterable, Hashable {
    case general, protection, alerts, locations, data, pro

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .protection: String(localized: "Protection")
        case .alerts: String(localized: "Alerts")
        case .locations: String(localized: "Locations")
        case .data: String(localized: "Privacy & Data")
        case .pro: "Egron Pro"
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .protection: "shield.lefthalf.filled"
        case .alerts: "bell.badge"
        case .locations: "globe.americas"
        case .data: "hand.raised"
        case .pro: "checkmark.seal"
        }
    }
}

struct SettingsNotice: Identifiable, Hashable {
    var id = UUID()
    var title: String
    var message: String
}

extension AppModel {
    /// A binding to one stored setting; writes go through `updateSettings`.
    func setting<V>(_ keyPath: WritableKeyPath<AppSettings, V>) -> Binding<V> {
        Binding(get: { self.settings[keyPath: keyPath] }, set: { v in self.updateSettings { $0[keyPath: keyPath] = v } })
    }
}

extension View {
    /// The `OK` alert every Settings tab uses to report a failed action.
    func settingsNotice(_ notice: Binding<SettingsNotice?>) -> some View {
        alert(notice.wrappedValue?.title ?? "", isPresented: Binding(get: { notice.wrappedValue != nil }, set: { if !$0 { notice.wrappedValue = nil } }),
              presenting: notice.wrappedValue) { _ in
            Button("OK", role: .cancel) {}
        } message: { Text($0.message) }
    }
}

#Preview("Settings") { SettingsScreen().environment(AppModel.preview).frame(width: 640, height: 560) }
