import SwiftUI
import EgronCore

struct NetworkMonitorScreen: View {
    @Environment(AppModel.self) private var model
    @State private var vm = MonitorViewModel()
    @AppStorage("egron.monitor.showInspector") private var showInspector = true

    var body: some View {
        // On macOS 27.0 a narrow window can cycle through constraint updates when
        // the inspector participates in the navigation split. Keep it inside the detail.
        let version = ProcessInfo.processInfo.operatingSystemVersion
        Group {
            if version.majorVersion == 27 && version.minorVersion == 0 {
                HSplitView {
                    monitor
                    if showInspector {
                        inspector.frame(minWidth: 280, idealWidth: 300, maxWidth: 380)
                    }
                }
            } else {
                monitor.inspector(isPresented: $showInspector) {
                    inspector.inspectorColumnWidth(min: 280, ideal: 300, max: 380)
                }
            }
        }
        .navigationTitle(Route.networkMonitor.title)
        .navigationSubtitle(model.monitorSummary)
        .toolbar {
            if model.timeSelection != nil {
                ToolbarItem(placement: .primaryAction) { TimeSelectionButton() }
            }
            ToolbarItem(placement: .primaryAction) { MonitorGroupingPicker() }
            ToolbarItem(placement: .primaryAction) { MonitorFiltersMenu() }
            ToolbarItem(placement: .primaryAction) { MonitorModeMenu() }
            ToolbarItem(placement: .primaryAction) {
                Button { showInspector.toggle() } label: { Label("Inspector", systemImage: "sidebar.trailing") }
                    .help(showInspector ? "Hide Inspector" : "Show Inspector")
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .accessibilityLabel(showInspector ? "Hide Inspector" : "Show Inspector")
            }
        }
        .confirmationDialog(vm.appDecision.map { DecisionText.title($0) } ?? "",
                            isPresented: Binding(get: { vm.appDecision != nil }, set: { if !$0 { vm.appDecision = nil } }),
                            titleVisibility: .visible, presenting: vm.appDecision) { request in
            Button(DecisionText.button(request), role: request.action == .deny ? .destructive : nil) {
                model.setAppWideDecision(request.action, for: request.app)
            }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(DecisionText.message(request, model: model))
        }
        .onChange(of: showInspector) { _, shown in
            if !shown { vm.pointer(false, over: .inspector) }
        }
        .onAppear { vm.start(model: model) }
        .onDisappear { vm.stop() }
        .onChange(of: model.selectedConnectionID) { _, id in
            if let id { vm.selectedGroupID = nil; vm.reveal(id) }
        }
        .onChange(of: vm.hasLoaded) { _, loaded in
            if loaded { vm.reveal(model.selectedConnectionID) }
        }
    }

    private var monitor: some View {
        VStack(spacing: 0) {
            MonitorTrafficStrip()
                .padding([.horizontal, .top], Theme.Spacing.screen)
                .padding(.bottom, Theme.Spacing.s)
            MonitorTable(vm: vm, showInspector: $showInspector)
        }
        // Keep the traffic labels and table from changing the split's minimum size.
        .frame(minWidth: 460, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    }

    private var inspector: some View {
        MonitorInspector(vm: vm)
            // Acting on a row from the inspector must not move the rows: it is part of the hold region.
            .contentShape(Rectangle())
            .onHover { vm.pointer($0, over: .inspector) }
            // Hiding the inspector under the pointer ends no hover: let go of the rows explicitly.
            .onDisappear { vm.pointer(false, over: .inspector) }
    }
}

private struct MonitorGroupingPicker: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Picker("Group by", selection: $model.monitorGrouping) {
            // Grouping by country needs locations.
            ForEach(ConnectionGrouping.allCases.filter { $0 != .countries || model.settings.showLocations }) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .help("Group connections by")
        .accessibilityLabel("Group by")
    }
}

private struct MonitorFiltersMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Menu {
            Section("Rule") {
                Picker("Rule", selection: $model.monitorFilter.decision) {
                    ForEach(MonitorDecision.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
            }
            Section("Activity") {
                Toggle("Live Only", isOn: $model.monitorFilter.liveOnly)
            }
            Section("Direction") {
                Picker("Direction", selection: $model.monitorFilter.direction) {
                    ForEach(MonitorFilter.Direction.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
            }
            Section("Protocol") {
                ForEach(TransportProtocol.allCases, id: \.self) { proto in
                    Toggle(proto.title, isOn: Binding(
                        get: { model.monitorFilter.transports.contains(proto) },
                        set: { if $0 { model.monitorFilter.transports.insert(proto) } else { model.monitorFilter.transports.remove(proto) } }))
                }
            }
            Divider()
            Button("Reset Filters") { model.monitorFilter = MonitorFilter() }.disabled(!model.monitorFilter.isActive)
        } label: {
            Label("Filters", systemImage: model.monitorFilter.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .help("Filter connections")
        .accessibilityLabel(model.monitorFilter.isActive ? "Filters, active" : "Filters")
    }
}

private struct MonitorModeMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Picker("Operating Mode", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                ForEach(OperatingMode.allCases) { Label($0.longTitle, systemImage: $0.symbolName).tag($0) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            Label(model.mode.longTitle, systemImage: model.mode.symbolName).labelStyle(.titleAndIcon)
        }
        .help(model.mode.summary)
        .accessibilityLabel("Operating mode: \(model.mode.longTitle)")
    }
}

#Preview("Network Monitor") {
    NetworkMonitorScreen().environment(AppModel.preview).frame(width: 1100, height: 720)
}
