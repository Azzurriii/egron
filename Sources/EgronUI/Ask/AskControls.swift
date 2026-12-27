#if EGRON_ASK_DEV
import SwiftUI
import EgronCore

extension AppModel {
    var canAsk: Bool { askEnabled && askStatus == .ready }

    func setAskEnabled(_ value: Bool) {
        askStatus = OnDeviceModel.status()
        askEnabled = value && askStatus == .ready
        UserDefaults.standard.set(askEnabled, forKey: "ask.onDevice")
    }
}

struct AskSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Toggle(isOn: Binding(get: { model.askEnabled }, set: model.setAskEnabled)) {
            HStack {
                Text("Ask Egron on this Mac")
                Spacer()
                Text(model.askStatus.rawValue).foregroundStyle(.secondary)
            }
        }
        .disabled(model.askStatus != .ready && !model.askEnabled)
        .onAppear { model.askStatus = OnDeviceModel.status() }
    }
}

@available(macOS 26, *)
struct AskSheetButton<Content: View>: View {
    @Environment(AppModel.self) private var model
    @State private var presented = false
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button {
            if model.requirePro(.askWorkflows) { presented = true }
        } label: {
            HStack {
                Label(title, systemImage: "sparkles")
                ProBadge()
            }
        }
        .sheet(isPresented: $presented) {
            if model.canAsk && model.isPro { content() }
        }
        .onChange(of: model.canAsk && model.isPro) { if !$1 { presented = false } }
    }
}
#endif
