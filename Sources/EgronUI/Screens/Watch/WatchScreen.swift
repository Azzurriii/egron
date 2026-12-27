import SwiftUI
import UserNotifications
import EgronCore

extension AppModel {
    func activityWatch() -> ActivityWatch {
        let pins = rules.compactMap { rule -> AppRef? in
            guard case .app(let ref) = rule.condition.app, ref.pinnedHash != nil else { return nil }
            return ref
        }
        return ActivityWatch(ledger: ledger, connections: connections, pins: pins, showLocations: settings.showLocations, now: clock())
    }

    func notifyWatch() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "watchNotifications"), Bundle.main.bundleIdentifier != nil else { return }
        let day = Calendar.current.startOfDay(for: clock())
        guard defaults.object(forKey: "watchLastNotification") as? Date != day else { return }
        let muted = Set(defaults.stringArray(forKey: "watchMuted") ?? [])
        guard activityWatch().findings.contains(where: { !muted.contains($0.id) }) else { return }
        let content = UNMutableNotificationContent()
        content.title = "Unusual network activity"
        content.body = "Review today’s activity in Watch."
        let request = UNNotificationRequest(identifier: "watch", content: content, trigger: nil)
        Task {
            do {
                try await UNUserNotificationCenter.current().add(request)
                defaults.set(day, forKey: "watchLastNotification")
            } catch { fail("Watch notification failed", error.localizedDescription) }
        }
    }
}

struct WatchScreen: View {
    @Environment(AppModel.self) private var model
    @AppStorage("watchNotifications") private var notifications = false
    @State private var muted = Set(UserDefaults.standard.stringArray(forKey: "watchMuted") ?? [])
    @State private var report: ActivityWatch?

    var body: some View {
        List {
            if let report {
                Section("Today") {
                    LabeledContent("Uploaded", value: Formatting.bytes(report.today.bytesOut))
                    LabeledContent("Downloaded", value: Formatting.bytes(report.today.bytesIn))
                    LabeledContent("Connections", value: Formatting.count(report.today.connections))
                    LabeledContent("Denied", value: Formatting.count(report.today.denied))
                }
                #if EGRON_ASK_DEV
                if #available(macOS 26, *), model.canAsk {
                    DailySummary(report: report, muted: muted)
                }
                #endif
                Section("Unusual activity") {
                    let visible = report.findings.filter { !muted.contains($0.id) }
                    if visible.isEmpty {
                        ContentUnavailableView("No unusual activity found", systemImage: Route.watch.symbolName,
                            description: Text("Watch needs seven active days of history for each app."))
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(visible) { item in
                        HStack {
                            AppIconTile(app: item.app, size: 32)
                            VStack(alignment: .leading) {
                                Text(item.app.name).font(.headline)
                                ForEach(item.signals.indices, id: \.self) { index in
                                    Text(description(item.signals[index]))
                                }
                            }
                            Spacer()
                            Button("Show in Network Monitor") {
                                model.monitorRange = .h24
                                model.navigate(to: .networkMonitor, search: ConnectionQuery.Term(field: .app, value: item.app.name).text)
                            }
                            Menu("Actions") {
                                Button("Create Rule…") { model.presentNewRuleEditor(forApp: item.app) }
                                Button("Stop Reporting This App") { muted.insert(item.id) }
                            }.fixedSize()
                        }.padding(.vertical, 6)
                    }
                }
                if !muted.isEmpty {
                    Section("Ignored applications") {
                        ForEach(muted.sorted(), id: \.self) { id in
                            LabeledContent(model.ledger.apps[id]?.name ?? id) {
                                Button("Resume Reporting") { muted.remove(id) }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Watch")
        .navigationSubtitle("Changes from typical activity can be harmless.")
        .toolbar {
            Toggle("Notifications", isOn: Binding(get: { notifications }, set: { enabled in
                guard enabled else { notifications = false; return }
                guard Bundle.main.bundleIdentifier != nil else {
                    model.fail("Notifications unavailable", "Open the installed Egron app.")
                    return
                }
                Task {
                    notifications = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) == true
                    if !notifications { model.fail("Notifications unavailable", "Check Egron in System Settings, Notifications.") }
                }
            }))
        }
        .onChange(of: muted) { UserDefaults.standard.set(muted.sorted(), forKey: "watchMuted") }
        .onChange(of: model.connections.isEmpty) { report = model.activityWatch() }
        .onChange(of: model.settings.showLocations) { report = model.activityWatch() }
        .task {
            while !Task.isCancelled {
                report = model.activityWatch()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func description(_ signal: ActivityWatch.Signal) -> String {
        switch signal {
        case .upload(let bytes, let typical): "Uploaded \(Formatting.bytes(bytes)), typical daily upload \(Formatting.bytes(typical))"
        case .country(let name): "New destination country, \(name)"
        case .changedProgram: "Program changed since its rule was created"
        }
    }
}
