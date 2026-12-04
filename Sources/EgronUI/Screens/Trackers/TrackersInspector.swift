import SwiftUI
import EgronCore

/// The tracker hosts one app contacted, with counts, and the switch that blocks them.
struct TrackersAppInspector: View {
    @Environment(AppModel.self) private var model
    let entry: AppTrackers?

    var body: some View {
        if let entry {
            details(entry)
        } else {
            ContentUnavailableView("No App Selected", systemImage: Route.trackers.symbolName,
                                   description: Text("Select an app to see the trackers it contacted."))
        }
    }

    private func details(_ entry: AppTrackers) -> some View {
        let blocking = model.trackerBlocking(for: entry.app)
        return Form {
            Section {
                HStack(spacing: Theme.Spacing.m) {
                    AppIconTile(app: entry.app, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.app.name).font(.title3.weight(.semibold)).lineLimit(2)
                        Text("\(entry.trackerCount) \(entry.trackerCount == 1 ? "tracker" : "trackers") from \(entry.companies.count) \(entry.companies.count == 1 ? "company" : "companies")")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Connections", value: Formatting.count(entry.connections)).tabularNumbers()
                LabeledContent("Blocked", value: Formatting.count(entry.blocked)).tabularNumbers()
            }

            Section {
                TrackerBlockSwitch(app: entry.app)
            } footer: {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Adds a rule in the “Blocked Trackers” group that denies each tracker domain \(entry.app.name) contacted. Turn off to remove them.")
                    if !blocking.needed.isEmpty {
                        Text("Left alone because the app needs them: \(blocking.needed.joined(separator: ", ")).")
                    }
                }
            }

            Section("Trackers") {
                ForEach(entry.contacts) { contact in
                    ContactRow(contact: contact)
                        .contextMenu {
                            Button("Show in Network Monitor") { model.navigate(to: .networkMonitor, search: contact.host) }
                            Button("Copy Host Name") { copy(contact.host) }
                        }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// The trackers of one company and the apps that contacted them.
struct TrackersCompanyInspector: View {
    @Environment(AppModel.self) private var model
    let entry: CompanyTrackers?

    var body: some View {
        if let entry {
            details(entry)
        } else {
            ContentUnavailableView("No Company Selected", systemImage: Route.trackers.symbolName,
                                   description: Text("Select a company to see which apps contacted its trackers."))
        }
    }

    private func details(_ entry: CompanyTrackers) -> some View {
        let byApp = Dictionary(grouping: entry.contacts, by: \.app.id)
        let apps = byApp.values.compactMap(\.first?.app).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return Form {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.company).font(.title3.weight(.semibold))
                    Text(entry.trackers.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
                }
                LabeledContent("Apps", value: Formatting.count(entry.appCount)).tabularNumbers()
                LabeledContent("Connections", value: Formatting.count(entry.connections)).tabularNumbers()
                LabeledContent("Blocked", value: Formatting.count(entry.blocked)).tabularNumbers()
            }

            ForEach(apps, id: \.id) { app in
                Section {
                    ForEach(byApp[app.id] ?? []) { item in
                        ContactRow(contact: item.contact)
                            .contextMenu {
                                Button("Show in Network Monitor") { model.navigate(to: .networkMonitor, search: item.contact.host) }
                                Button("Copy Host Name") { copy(item.contact.host) }
                            }
                    }
                    TrackerBlockSwitch(app: app)
                } header: {
                    HStack(spacing: Theme.Spacing.s) {
                        AppIconTile(app: app, size: 16)
                        Text(app.name)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ContactRow: View {
    let contact: TrackerContact

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(contact.host).font(.egMonoSmall).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                HStack(spacing: Theme.Spacing.xs) {
                    Text("\(contact.tracker.name), \(contact.tracker.category.title)")
                    if contact.tracker.isNeeded {
                        TagLabel("Needed", tone: .info)
                            .help("Apps need this service to work for you, so Egron reports it and never blocks it.")
                    } else if !contact.tracker.isListed(contact.domain) {
                        TagLabel("Not on list", tone: .neutral)
                            .help("This domain also serves \(contact.tracker.company)’s own sign-in or website, so Known Trackers leaves it alone. Turning on “Block this app’s trackers” still blocks it for this app.")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: Theme.Spacing.s)
            VStack(alignment: .trailing, spacing: 2) {
                if contact.allowed > 0 {
                    Text("\(Formatting.count(contact.allowed)) allowed").foregroundStyle(Theme.allowed)
                }
                if contact.blocked > 0 {
                    Text("\(Formatting.count(contact.blocked)) blocked").foregroundStyle(Theme.denied)
                }
            }
            .font(.caption).tabularNumbers()
        }
        .accessibilityElement(children: .combine)
    }
}

@MainActor private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

#Preview("App inspector, nothing selected") {
    TrackersAppInspector(entry: nil).environment(AppModel.preview).frame(width: 320, height: 500)
}
