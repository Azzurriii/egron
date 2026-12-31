import SwiftUI
import AppKit
import EgronCore

struct MonitorTable: View {
    @Environment(AppModel.self) private var model
    @Bindable var vm: MonitorViewModel
    @Binding var showInspector: Bool

    var body: some View {
        if vm.emptyReason == .noConnections {
            MonitorEmptyView(reason: .noConnections, vm: vm)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            table
        }
    }

    private var table: some View {
        @Bindable var model = model
        // Read expansion here so opening a group always gets the latest child list.
        let expanded = model.monitorExpanded
        return Table(of: MonitorRow.self, selection: selection, sortOrder: $vm.sortOrder, columnCustomization: $model.monitorColumns) {
            TableColumn(vm.firstColumnTitle, value: \.title) { item in
                MonitorCell(id: item.id, vm: vm) { row in
                    // Cells made while scrolling or expanding lose the environment, and the flag needs the model.
                    MonitorNameCell(row: row).environment(model)
                }
            }
            .width(min: 160, ideal: 220)
            .customizationID("name")
            TableColumn("Rule", value: \.ruleRank) { item in
                MonitorCell(id: item.id, vm: vm) { row in
                    RuleBadge(row.verdict)
                }
            }
            .width(min: 40, ideal: 58, max: 64)
            .customizationID("rule")
            if model.settings.showLocations {
                TableColumn("Location", value: \.location) { item in
                    MonitorCell(id: item.id, vm: vm) { row in
                        Text(row.location).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .width(min: 80, ideal: 120)
                .customizationID("location")
            }
            TableColumn("Network", value: \.network) { item in
                MonitorCell(id: item.id, vm: vm) { row in
                    Text(row.network).foregroundStyle(.secondary).lineLimit(1).help(row.network)
                }
            }
            .width(min: 80, ideal: 130)
            .customizationID("network")
            TableColumn("Interface", value: \.interface) { item in
                MonitorCell(id: item.id, vm: vm) { row in
                    Text(row.interface).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .width(min: 80, ideal: 140)
            .customizationID("interface")
            .defaultVisibility(.hidden)
            TableColumn("Port", value: \.port) { item in
                MonitorCell(id: item.id, vm: vm) { row in
                    if row.isGroup { EmptyView() } else {
                        Text(row.portText).foregroundStyle(.secondary).tabularNumbers().lineLimit(1)
                            .help(PortServices.display(UInt16(clamping: row.port)))
                    }
                }
            }
            .width(min: 56, ideal: 90)
            .customizationID("port")
            TableColumn("Sent", value: \.sent) { item in
                MonitorCell(id: item.id, vm: vm) { row in
                    Text(Formatting.bytes(row.sent)).fontWeight(row.isGroup ? .semibold : .regular).tabularNumbers()
                }
            }
            .width(min: 56, ideal: 78)
            .alignment(.numeric)
            .customizationID("sent")
            TableColumn("Received", value: \.received) { item in
                MonitorCell(id: item.id, vm: vm) { row in
                    Text(Formatting.bytes(row.received)).fontWeight(row.isGroup ? .semibold : .regular).tabularNumbers()
                }
            }
            .width(min: 64, ideal: 84)
            .alignment(.numeric)
            .customizationID("received")
            TableColumn("Last", value: \.lastSeen) { item in
                MonitorCell(id: item.id, vm: vm) { row in
                    MonitorLastCell(row: row, vm: vm)
                }
            }
            .width(min: 56, ideal: 84)
            .alignment(.trailing)
            .customizationID("last")
        } rows: {
            ForEach(vm.tableGroups) { group in
                DisclosureTableRow(group, isExpanded: expansion(group.id)) {
                    // Keep one real child for the native disclosure triangle while collapsed.
                    ForEach(group.servers.prefix(expanded.contains(group.id) ? group.childCount : 1)) { TableRow($0) }
                }
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let row = vm.rowsByID[id] { MonitorRowMenu(vm: vm, row: row) }
        } primaryAction: { ids in
            guard let id = ids.first, let row = vm.rowsByID[id] else { return }
            if row.isGroup { vm.setExpanded(id, !vm.isExpanded(id)) } else { showInspector = true }
        }
        .onChange(of: model.monitorColumns[visibility: "interface"]) { _, visibility in
            if visibility != .visible { vm.stopSorting(by: \MonitorRow.interface) }
        }
        .onChange(of: model.monitorColumns[visibility: "network"]) { _, visibility in
            if visibility == .hidden { vm.stopSorting(by: \MonitorRow.network) }
        }
        .alternatingRowBackgrounds(vm.emptyReason == nil ? .enabled : .disabled)
        .overlay { if let reason = vm.emptyReason { MonitorEmptyView(reason: reason, vm: vm) } }
        // Rows stay where they are while the pointer is over the list (see `MonitorViewModel.holdsRowOrder`).
        .onHover { vm.pointer($0, over: .list) }
        .accessibilityLabel("Connections")
    }

    private var selection: Binding<String?> {
        Binding(
            get: { model.selectedConnectionID ?? vm.selectedGroupID },
            set: { id in
                if let id, vm.rowsByID[id]?.isGroup == true {
                    vm.selectedGroupID = id
                    model.selectedConnectionID = nil
                } else {
                    vm.selectedGroupID = nil
                    model.selectedConnectionID = id
                }
            })
    }

    private func expansion(_ id: String) -> Binding<Bool> {
        Binding(get: { vm.isExpanded(id) }, set: { vm.setExpanded(id, $0) })
    }
}

// MARK: - Cells

/// Keep observation of live values inside mounted cells, outside the table row builder.
private struct MonitorCell<Content: View>: View {
    let id: String
    let vm: MonitorViewModel
    @ViewBuilder let content: (MonitorRow) -> Content

    var body: some View {
        if let row = vm.rowsByID[id] { content(row) }
    }
}

private struct MonitorNameCell: View {
    let row: MonitorRow

    var body: some View {
        if row.isGroup { group } else { server }
    }

    private var group: some View {
        HStack(spacing: Theme.Spacing.s) {
            groupIcon
            Text(row.title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            Text(Formatting.count(row.childCount))
                .font(.caption).foregroundStyle(.secondary).tabularNumbers()
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(.quaternary, in: Capsule())
                .accessibilityLabel("\(row.childCount) servers")
        }
    }

    @ViewBuilder private var groupIcon: some View {
        switch row.grouping {
        case .apps:
            if let app = row.app { AppIconTile(app: app, size: 20) }
        case .domains:
            Image(systemName: "network").foregroundStyle(.secondary).frame(width: 20, height: 20)
        case .countries:
            if let code = row.countryCode, code != "??" { CountryTag(code) }
            else { Image(systemName: "globe").foregroundStyle(.secondary).frame(width: 20, height: 20) }
        }
    }

    private var server: some View {
        HStack(spacing: Theme.Spacing.s) {
            if row.subtitle != nil, let app = row.app { AppIconTile(app: app, size: 16) }
            Text(row.title).lineLimit(1).truncationMode(.middle)
            if let sub = row.subtitle { Text(sub).foregroundStyle(.secondary).lineLimit(1) }
            if row.isIncoming {
                Image(systemName: "arrow.down.left").font(.caption).foregroundStyle(.secondary)
                    .help("Incoming connection").accessibilityLabel("Incoming")
            }
        }
    }
}

private struct MonitorLastCell: View {
    let row: MonitorRow
    let vm: MonitorViewModel

    var body: some View {
        let time = TimeText.since(row.lastSeen, to: vm.now)
        HStack(spacing: 5) {
            if row.isLive && !row.isGroup { LiveDot(size: 6) }
            Text(time)
                .foregroundStyle(row.isGroup ? .primary : .secondary).tabularNumbers()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.isLive ? "Live, last activity \(time)" : "Last activity \(time)")
    }
}

// MARK: - Context menu

private struct MonitorRowMenu: View {
    @Environment(AppModel.self) private var model
    let vm: MonitorViewModel
    let row: MonitorRow

    var body: some View {
        if let c = row.connection {
            Button("Allow", systemImage: "checkmark.circle") { model.setDecision(.allow, for: c) }
                .disabled(!c.isDenied)
            Button("Deny", systemImage: "minus.circle") { model.setDecision(.deny, for: c) }
                .disabled(c.isDenied)
            Divider()
            Button("Create Rule…", systemImage: "plus.rectangle.on.rectangle") { model.presentNewRuleEditor(for: c) }
            Button("Show Related", systemImage: "magnifyingglass") { model.showInMonitor(c) }
            Divider()
            Button("Copy Address", systemImage: "doc.on.doc") { copy(c.endpoint.ip) }
            if let host = c.endpoint.host { Button("Copy Host Name") { copy(host) } }
        } else {
            if let app = row.app {
                Button("Allow All Connections…", systemImage: "checkmark.circle") { vm.appDecision = AppDecisionRequest(app: app, action: .allow) }
                Button("Deny All Connections…", systemImage: "minus.circle") { vm.appDecision = AppDecisionRequest(app: app, action: .deny) }
                Button("New Rule for This App…", systemImage: "plus") { model.presentNewRuleEditor(forApp: app) }
                Divider()
            }
            Button(vm.isExpanded(row.id) ? "Collapse" : "Expand", systemImage: vm.isExpanded(row.id) ? "chevron.up" : "chevron.down") {
                vm.setExpanded(row.id, !vm.isExpanded(row.id))
            }
            if row.countryCode != "??" {
                Button("Show Related", systemImage: "magnifyingglass") { model.searchText = row.title }
            }
            Button("Copy Name") { copy(row.title) }
        }
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

// MARK: - Empty states

private struct MonitorEmptyView: View {
    @Environment(AppModel.self) private var model
    let reason: MonitorEmptyReason
    let vm: MonitorViewModel

    var body: some View {
        switch reason {
        case .noConnections:
            ContentUnavailableView {
                Label("No Connections Yet", systemImage: "waveform.path.ecg")
            } description: {
                Text("Connections appear here as apps use the network.")
                if case .active = model.status {} else { Text(model.status.localizedText) }
            }
        case .outOfRange(let range):
            ContentUnavailableView {
                Label("No Connections in This Range", systemImage: "clock.arrow.circlepath")
            } description: {
                Text("Nothing used the network \(range.localizedPhrase).")
            } actions: {
                if let wider = TrafficRange.monitorRanges.first(where: { $0.duration > range.duration }) {
                    Button("Show \(wider.localizedTitle)") { model.monitorRange = wider }
                }
            }
        case .noneInSelection:
            ContentUnavailableView {
                Label("No Connections in This Time", systemImage: "clock.arrow.circlepath")
            } description: {
                Text("Nothing was active in the selected time.")
            } actions: {
                Button("Clear Selection") { model.timeSelection = nil }
            }
        case .noSearchResults(let term):
            ContentUnavailableView.search(text: term)
        case .filtered:
            ContentUnavailableView {
                Label("No Matching Connections", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("No connections match the current filters.")
            } actions: {
                Button("Reset Filters") { model.monitorFilter = MonitorFilter() }
            }
        }
    }
}
