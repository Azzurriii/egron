import AppKit
import SwiftUI
import UniformTypeIdentifiers
import EgronCore

extension UTType {
    static var littleSnitchRules: UTType { UTType(filenameExtension: "lsrules") ?? .json }
}

struct FirewallTransfer: Identifiable {
    let id = UUID()
    var name: String
    var policy: FirewallImport?
    var export: LittleSnitchExport?
}

struct FirewallTransferSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var transfer: FirewallTransfer
    @State private var address = ""
    @State private var source: URL?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(transfer.name).font(.title2.bold()).lineLimit(2)
            if let export = transfer.export {
                Text(String(localized: "Will export \(export.count) rules"))
                List { skipped(export.skipped) }
            } else if let policy = transfer.policy {
                if let source {
                    Text(source.absoluteString).textSelection(.enabled)
                    Label("The publisher can change these rules, including priority allow rules, on each weekly update.",
                          systemImage: "exclamationmark.triangle")
                }
                preview(policy)
            } else {
                TextField("HTTPS URL for a .lsrules file", text: $address).disabled(loading)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if loading { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if let export = transfer.export {
                    Button("Export…") { save(export) }.disabled(export.count == 0).keyboardShortcut(.defaultAction)
                } else if let policy = transfer.policy {
                    Button(source == nil ? "Import" : "Subscribe") {
                        guard let group = model.importFirewall(policy, name: transfer.name, subscription: source) else {
                            error = "Already subscribed to this address."
                            return
                        }
                        model.select(.ruleGroup(group.id))
                        dismiss()
                    }
                    .disabled(policy.isEmpty || (source != nil && !policy.skipped.isEmpty))
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Preview") { loading = true; error = nil }
                        .keyboardShortcut(.defaultAction)
                        .disabled(loading || BlocklistDownload.subscriptionURL(address) == nil)
                }
            }
        }
        .padding(20).frame(width: 580)
        .task(id: loading) {
            guard loading, let url = BlocklistDownload.subscriptionURL(address) else { return }
            defer { loading = false }
            do {
                let policy = try await BlocklistDownload.ruleGroup(url)
                transfer = FirewallTransfer(name: AppModel.subscriptionName(for: url), policy: policy)
                source = url
                if !policy.skipped.isEmpty { error = "Subscriptions require a file with no skipped items." }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func preview(_ policy: FirewallImport) -> some View {
        let exact = policy.items.indices.filter { policy.items[$0].change == nil }
        let changed = policy.items.indices.filter { policy.items[$0].change != nil }
        return List {
            Section(String(localized: "Will Import (\(exact.count + policy.entries.count))")) {
                ForEach(exact, id: \.self) { row(policy.items[$0]) }
                ForEach(policy.entries.indices, id: \.self) { i in
                    Text(String(localized: "Blocklist: \(policy.entries[i].value)"))
                }
            }
            Section(String(localized: "Changed to Fit (\(changed.count))")) {
                ForEach(changed, id: \.self) { row(policy.items[$0]) }
            }
            skipped(policy.skipped)
        }
        .frame(height: 340)
    }

    private func row(_ item: FirewallImport.Item) -> some View {
        let c = item.condition
        let process = switch c.app {
        case .app(let ref): ref.identifyBy == .signature ? "\(ref.teamID ?? "Apple")/\(ref.bundleID ?? ref.name)" : ref.path ?? ref.name
        default: "All applications"
        }
        return VStack(alignment: .leading) {
            Text("\(item.action.title) \(process) → \(c.server.phrase)")
            Text([c.direction.title, String(localized: "Protocol: \(c.transport.title)"), String(localized: "Port: \(c.port == .any ? String(localized: "Any") : c.port.title)"),
                  item.priority ? "Priority" : nil, item.enabled ? nil : "Disabled"].compactMap { $0 }.joined(separator: ", "))
                .foregroundStyle(.secondary)
            if let change = item.change { Text(change) }
            if !item.notes.isEmpty { Text(item.notes).foregroundStyle(.secondary) }
        }
    }

    private func skipped(_ reasons: [String]) -> some View {
        Section(String(localized: "Skipped (\(reasons.count))")) {
            ForEach(reasons.indices, id: \.self) { Text(reasons[$0]) }
        }
    }

    private func save(_ export: LittleSnitchExport) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.littleSnitchRules]
        panel.nameFieldStringValue = "Egron Rules.lsrules"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try export.data.write(to: url, options: .atomic); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
