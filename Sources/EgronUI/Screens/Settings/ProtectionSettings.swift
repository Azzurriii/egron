import SwiftUI
import EgronCore

struct ProtectionSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Picker("When no rule matches", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                    ForEach(OperatingMode.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Filter connections", isOn: Binding(get: { model.filterEnabled }, set: { model.setFilterEnabled($0) }))
                pauseRow
                Toggle("Switch profiles automatically", isOn: model.setting(\.switchProfilesAutomatically))
            } header: {
                Text("Filtering")
            } footer: {
                Text(model.mode.summary)
            }
            if !model.trackerCatalog.isEmpty {
                Section {
                    Toggle("Block known trackers", isOn: Binding(get: { model.isTrackerListBlocking },
                                                                 set: { model.setTrackerListEnabled($0) }))
                } header: {
                    Text("Trackers")
                } footer: {
                    Text("Uses the built-in Known Trackers list of analytics, advertising and crash reporting servers. Add exceptions in Blocklists. Tracker data from Exodus Privacy (ODbL).")
                }
            }
            Section {
                Toggle("Allow incoming connections from the local network", isOn: model.setting(\.allowIncomingFromLocalNetwork))
            } header: {
                Text("Incoming Connections")
            } footer: {
                Text("Keeps printers, AirPlay and your iPhone working when no rule matches. On public Wi-Fi this also lets in others on that network.")
            }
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
