import SwiftUI
import EgronCore

/// "Check a domain or IP address": a pure lookup against the lists on this Mac. Nothing is sent anywhere.
struct BlocklistCheckCard: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var result: BlocklistCheck = .empty
    @FocusState private var fieldFocused: Bool

    var onShowList: (UUID) -> Void

    private struct TaskKey: Hashable { var query: String; var lists: Int }

    /// Re-runs the check when the text or anything that can change the answer (lists on/off, entries) changes.
    private var taskKey: TaskKey {
        var h = Hasher()
        for l in model.blocklists { h.combine(l.version); h.combine(l.status) }
        return TaskKey(query: query, lists: h.finalize())
    }

    var body: some View { card }

    private var card: some View {
        Card {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text("Check an address").font(.egSectionTitle)
                HStack(spacing: Theme.Spacing.s) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Domain or IP address", text: $query)
                        .textFieldStyle(.plain)
                        .font(.egMonoSmall)
                        .autocorrectionDisabled()
                        .focused($fieldFocused)
                        .accessibilityLabel("Domain or IP address to check")
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .help("Clear address").accessibilityLabel("Clear address")
                    }
                }
                .padding(.horizontal, Theme.Spacing.m).padding(.vertical, 7)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
                resultRow
            }
        }
        .task(id: taskKey) {
            let q = query
            if q.trimmingCharacters(in: .whitespaces).isEmpty { result = .empty; return }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            result = model.checkBlocklists(q)
        }
    }

    @ViewBuilder private var resultRow: some View {
        switch result {
        case .empty:
            line(symbol: "info.circle", color: .secondary,
                 text: String(localized: "Type a domain or IP address to see which list, if any, blocks it."))
        case .blocked(let listName, let entry):
            let list = model.blocklists.first { $0.isEnabled && $0.name == listName }
            line(symbol: "minus.circle.fill", color: Theme.denied,
                 text: String(localized: "Blocked by “\(listName)”. It matches \(entry)."), tint: Theme.denied) {
                if let list {
                    Button("Show List") { onShowList(list.id) }
                    Button("Allow Exception…") {
                        // Known Trackers is free, and so are exceptions to it.
                        guard list.isBuiltIn || model.requirePro(.blocklists) else { return }
                        model.presentBlocklistException(for: list, query: query)
                    }
                    .help("Create an allow rule that overrides this list for this address")
                }
            }
        case .reported(let id, let name):
            line(symbol: "list.bullet", color: .secondary, text: [name, String(localized: "Report Only")].commaJoined) {
                Button("Show List") { onShowList(id) }
            }
        case .onDisabledList(let listName):
            line(symbol: "checkmark.circle.fill", color: Theme.allowed,
                 text: String(localized: "Not blocked. It is on “\(listName)”, but that list is turned off."), tint: Theme.allowed) {
                if let list = model.blocklists.first(where: { !$0.isEnabled && $0.name == listName }) {
                    Button("Show List") { onShowList(list.id) }
                }
            }
        case .clear:
            line(symbol: "checkmark.circle.fill", color: Theme.allowed,
                 text: String(localized: "Not on any enabled list. Your rules and mode still decide this connection."), tint: Theme.allowed)
        }
    }

    private func line<Actions: View>(symbol: String, color: Color, text: String, tint: Color? = nil,
                                     @ViewBuilder actions: () -> Actions = { EmptyView() }) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(text).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
            actions().controlSize(.small)
        }
        .padding(.horizontal, Theme.Spacing.m).padding(.vertical, Theme.Spacing.s)
        .background((tint ?? .secondary).opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}
