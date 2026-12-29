import SwiftUI
import EgronCore

struct ProtectionSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Picker("When no rule matches", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                    ForEach(OperatingMode.allCases) { Text($0.localizedTitle).tag($0) }
                }
                DenyWhenNoAppToAskToggle()
                Toggle(isOn: Binding(get: { model.filterEnabled }, set: { model.setFilterEnabled($0) })) {
                    Text(String(localized: "Protection.FilterConnections", defaultValue: "Filter connections", comment: "The switch that turns the network filter on and off."))
                }
                    .disabled(model.lockdown)
                pauseRow
                Toggle("Switch profiles automatically", isOn: model.setting(\.switchProfilesAutomatically))
            } header: {
                Text("Filtering")
            }
            Section("Lockdown") {
                LockdownToggle()
            }
            if !model.trackerCatalog.isEmpty {
                Section {
                    Toggle("Block known trackers", isOn: Binding(get: { model.isTrackerListBlocking },
                                                                 set: { model.setTrackerListEnabled($0) }))
                } header: {
                    Text("Trackers")
                } footer: {
                    Text("Tracker data from Exodus Privacy (ODbL).").font(.caption)
                }
            }
            Section("Incoming Connections") {
                Toggle("Allow incoming connections from the local network", isOn: model.setting(\.allowIncomingFromLocalNetwork))
            }
            EncryptedDNSSection()
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var pauseRow: some View {
        if let pause = model.pause {
            LabeledContent {
                PauseControl()
            } label: {
                Text("Protection is paused")
                PauseTimeLeft(pause: pause)
            }
        } else {
            LabeledContent("Pause protection") { PauseControl() }
        }
    }
}

private struct DenyWhenNoAppToAskToggle: View {
    @State private var confirm = false
    @Environment(AppModel.self) private var model

    var body: some View {
        let isOn = model.settings.denyWhenNoAppToAsk
        Toggle("Deny connections when Egron is not running to ask", isOn: Binding(get: { isOn }, set: { on in
            if on { confirm = true } else { model.updateSettings { $0.denyWhenNoAppToAsk = false } }
        }))
        // It only matters when alerts are shown, but it can always be switched off.
        .disabled(!isOn && (model.mode != .alert || !model.settings.showAlerts))
        .confirmationDialog("Deny connections while Egron is not running?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Turn On", role: .destructive) { model.updateSettings { $0.denyWhenNoAppToAsk = true } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Apps without a rule will stay offline until Egron opens, even after a restart.")
        }
    }
}

private struct LockdownToggle: View {
    @State private var confirmLockdown = false
    @Environment(AppModel.self) private var model

    var body: some View {
        Toggle("Block internet and local network access", isOn: Binding(get: { model.lockdown }, set: { on in
            if on { confirmLockdown = true } else { model.setLockdown(false) }
        }))
        .disabled(!model.lockdown && !(model.status.isFiltering && model.filterEnabled))
        .confirmationDialog("Turn on Lockdown?", isPresented: $confirmLockdown, titleVisibility: .visible) {
            Button("Turn On Lockdown", role: .destructive) { model.setLockdown(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This Mac will lose internet and local network access. Calls and downloads may stop. Lockdown stays on even if you quit Egron. You can end it from the menu bar or here.")
        }
        .help(model.lockdown ? "End Lockdown and resume normal filtering" : "Block network connections except loopback and macOS DHCP")
    }
}
