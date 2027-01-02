import SwiftUI
import EgronCore

/// Picks a well-known public list or takes an HTTPS address. Nothing is downloaded until the user subscribes.
struct BlocklistSubscribeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var onSubscribed: (UUID) -> Void

    @State private var reportOnly = false
    @State private var address = ""
    @State private var name = ""
    @State private var inFlight: Set<URL> = []
    @State private var failure: ModelError?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ForEach(BlocklistDownload.offers) { offer in offerRow(offer) }
                } header: {
                    Text("Popular Lists")
                } footer: {
                    Text("Each list is maintained by its authors. Egron downloads it again every week.")
                }

                Section("Add by Address") {
                    TextField("Address", text: $address, prompt: Text(verbatim: "https://example.com/blocklist.txt"))
                        .textContentType(.URL)
                        .onSubmit(subscribeToAddress)
                    TextField("Name", text: $name, prompt: Text("Optional"))
                    HStack {
                        Text("Plain domains, hosts files, *.domain wildcards, ||domain^ rules, addresses and ranges. HTTPS only.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: Theme.Spacing.s)
                        if let url = addressURL, inFlight.contains(url) { ProgressView().controlSize(.small) }
                        Button("Subscribe") { subscribeToAddress() }
                            .disabled(addressURL == nil || addressURL.map(inFlight.contains) == true)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Toggle("Report only for new lists", isOn: $reportOnly)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(Theme.Spacing.m)
        }
        .frame(width: 560, height: 600)
        .alert(failure?.title ?? "", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
               presenting: failure) { _ in Button("OK", role: .cancel) {} } message: { Text($0.message) }
    }

    private func offerRow(_ offer: BlocklistDownload.Offer) -> some View {
        let subscribed = model.blocklists.contains { $0.remoteURL == offer.url }
        return HStack(alignment: .center, spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(offer.name).fontWeight(.medium)
                Text(offer.localizedSummary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(offer.url.host() ?? offer.url.absoluteString).font(.caption).foregroundStyle(.tertiary)
            }
            Spacer(minLength: Theme.Spacing.s)
            if inFlight.contains(offer.url) {
                ProgressView().controlSize(.small).accessibilityLabel("Downloading")
            } else if subscribed {
                Label("Subscribed", systemImage: "checkmark").labelStyle(.titleAndIcon).foregroundStyle(.secondary)
            } else {
                Button("Subscribe") { subscribe(offer.url, name: offer.name) }
            }
        }
        .padding(.vertical, 2)
    }

    private var addressURL: URL? { BlocklistDownload.subscriptionURL(address) }

    private func subscribeToAddress() {
        guard let url = addressURL else {
            if !address.trimmingCharacters(in: .whitespaces).isEmpty {
                failure = ModelError(title: String(localized: "Can’t use this address"), message: String(localized: "Enter an address that starts with https:// and names a server."))
            }
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        subscribe(url, name: trimmed.isEmpty ? nil : trimmed) {
            address = ""
            name = ""
        }
    }

    private func subscribe(_ url: URL, name: String?, then done: @escaping () -> Void = {}) {
        guard model.requirePro(.blocklists), !inFlight.contains(url) else { return }
        let reportOnly = reportOnly
        inFlight.insert(url)
        Task {
            defer { inFlight.remove(url) }
            do {
                let list = try await model.subscribeToBlocklist(url: url, name: name, reportOnly: reportOnly)
                done()
                onSubscribed(list.id)
            } catch {
                failure = ModelError(title: String(localized: "Couldn’t subscribe to “\(name ?? url.host() ?? url.absoluteString)”"), message: error.localizedText)
            }
        }
    }
}

#Preview("Subscribe") { BlocklistSubscribeSheet(onSubscribed: { _ in }).environment(AppModel.preview) }
