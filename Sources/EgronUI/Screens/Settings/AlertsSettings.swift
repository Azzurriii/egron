import SwiftUI
import EgronCore

struct AlertsSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Toggle("Show an alert for new connections", isOn: model.setting(\.showAlerts))
                if !model.settings.showAlerts {
                    Text("Alert Mode now allows connections without a rule.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Toggle("Play a sound when an alert appears", isOn: model.setting(\.playAlertSound)).disabled(!model.settings.showAlerts)
            }
            Section("Quick Decisions") {
                Picker("Allow and Deny apply to", selection: model.setting(\.defaultAlertScope)) {
                    ForEach(AlertDecision.ServerScope.allCases, id: \.self) { Text(Self.title($0)).tag($0) }
                }
                Picker("Allow and Deny are remembered", selection: rememberBinding) {
                    ForEach([AlertDecision.Remember.untilQuit, .forever], id: \.self) { Text($0.title).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private static func title(_ scope: AlertDecision.ServerScope) -> String {
        switch scope { case .host: "This server"; case .domain: "The whole domain"; case .any: "Any server" }
    }

    /// Alerts never remember “Once” through the quick buttons, so it is not offered; a stored `.once` reads as Forever.
    private var rememberBinding: Binding<AlertDecision.Remember> {
        Binding(get: { model.settings.defaultAlertRemember == .once ? .forever : model.settings.defaultAlertRemember },
                set: { value in model.updateSettings { $0.defaultAlertRemember = value } })
    }
}
