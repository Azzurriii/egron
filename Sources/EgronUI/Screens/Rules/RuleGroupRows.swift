import SwiftUI
import EgronCore

/// Rule groups nested under Rules in the sidebar. Rules can be dropped onto a group to move them there.
struct RuleGroupRows: View {
    @Environment(AppModel.self) private var model
    @State private var dropTarget: UUID?

    var body: some View {
        let counts = Dictionary(grouping: model.rules, by: \.groupID).mapValues(\.count)
        ForEach(model.groups.sorted { $0.sortOrder != $1.sortOrder ? $0.sortOrder < $1.sortOrder : $0.name < $1.name }) { group in
            row(for: group, count: counts[group.id] ?? 0)
        }
    }

    /// The tag must stay the outermost modifier, as in `SidebarView.row`, or the row cannot be selected.
    private func row(for group: RuleGroup, count: Int) -> some View {
        Label {
            Text(group.name)
        } icon: {
            Image(systemName: group.subscription == nil ? "circle.fill" : "link").imageScale(.small).foregroundStyle(Theme.color(for: group.color))
        }
        .badge(count)
        .opacity(group.isEnabled ? 1 : 0.5)
        .accessibilityValue(group.isEnabled ? "" : String(localized: "Group.TurnedOff", defaultValue: "Turned off", comment: "The state of one rule group."))
        .listRowBackground(dropTarget == group.id ? Theme.accent.opacity(0.25) : nil)
        .dropDestination(for: String.self) { payloads, _ in
            let ids = RuleDrag.ids(from: payloads)
            guard !ids.isEmpty, group.subscription == nil else { return false }
            for id in ids { model.moveRule(id, toGroup: group.id) }
            return true
        } isTargeted: { targeted in
            if targeted { dropTarget = group.id } else if dropTarget == group.id { dropTarget = nil }
        }
        .contextMenu { menu(for: group) }
        .tag(SidebarItem.ruleGroup(group.id))
    }

    @ViewBuilder
    private func menu(for group: RuleGroup) -> some View {
        if let source = group.subscription {
            Text(source.url.absoluteString)
            Text("Last updated: \(source.updatedAt.formatted(date: .abbreviated, time: .shortened))")
            if let error = source.lastError { Text("Last error: \(error)") }
            Button("Refresh Now", systemImage: "arrow.clockwise") { Task { await model.refreshRuleGroup(group.id) } }
                .disabled(model.refreshingRuleGroups.contains(group.id))
        } else {
            appearanceMenu(group)
        }
        Button(group.isEnabled ? "Turn Off" : "Turn On", systemImage: "poweroff") { model.setGroupEnabled(group.id, !group.isEnabled) }
        if let list = model.blocklists.first(where: { $0.ruleGroupID == group.id }) {
            Button("View Blocklist", systemImage: "shield.lefthalf.filled") {
                model.selectedBlocklistID = list.id
                model.navigate(to: .blocklists)
            }
        }
        specialActions(group)
    }

    @ViewBuilder private func appearanceMenu(_ group: RuleGroup) -> some View {
        Button("Rename…", systemImage: "pencil") { model.ruleGroupPrompt = .rename(group) }
        Menu("Color", systemImage: "paintpalette") {
            Picker("Color", selection: Binding(get: { group.color }, set: { color in
                var g = group; g.color = color; model.updateGroup(g)
            })) {
                ForEach(GroupColor.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            .pickerStyle(.inline)
        }
    }

    @ViewBuilder private func specialActions(_ group: RuleGroup) -> some View {
        if group.id == AppleServices.groupID, let rule = model.rule(id: AppleServices.ruleID), model.canLimitToAppleDomains(rule) {
            Toggle("Only Apple domains", isOn: Binding(get: { rule.condition.server == .appleDomains },
                                                       set: { model.setOnlyAppleDomains(rule.id, $0) }))
        }
        Divider()
        Button("New Rule Group…", systemImage: "folder.badge.plus") { model.ruleGroupPrompt = .new }
        Button("Delete Group…", systemImage: "trash", role: .destructive) { model.ruleGroupToDelete = group }
    }
}

/// The new, rename and delete prompts for rule groups. Attached to the main window so they work from any screen.
struct RuleGroupPrompts: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var nameDraft = ""

    func body(content: Content) -> some View {
        content
            .alert(model.ruleGroupPrompt?.title ?? "",
                   isPresented: Binding(get: { model.ruleGroupPrompt != nil }, set: { if !$0 { model.ruleGroupPrompt = nil } }),
                   presenting: model.ruleGroupPrompt) { prompt in
                TextField("Group name", text: $nameDraft)
                Button(prompt.confirmTitle) { commit(prompt) }
                Button("Cancel", role: .cancel) {}
            }
            .onChange(of: model.ruleGroupPrompt?.id) {
                if case .rename(let g) = model.ruleGroupPrompt { nameDraft = g.name } else { nameDraft = "" }
            }
            .confirmationDialog("Delete the group “\(model.ruleGroupToDelete?.name ?? "")”?",
                                isPresented: Binding(get: { model.ruleGroupToDelete != nil }, set: { if !$0 { model.ruleGroupToDelete = nil } }),
                                titleVisibility: .visible, presenting: model.ruleGroupToDelete) { group in
                Button("Delete Group and Its Rules", role: .destructive) { model.deleteGroup(group.id) }
                Button("Cancel", role: .cancel) {}
            } message: { group in
                let n = model.rules.filter { $0.groupID == group.id }.count
                if let list = model.blocklists.first(where: { $0.ruleGroupID == group.id }) {
                    Text([String(localized: "This also deletes \(n) rules."), String(localized: "This also deletes the group’s blocklist with \(list.entryCount) entries."),
                          String(localized: "Egron saves a firewall snapshot first.")].sentenceJoined)
                } else {
                    Text([n == 0 ? String(localized: "The group is empty.") : String(localized: "This also deletes \(n) rules."),
                          String(localized: "Egron saves a firewall snapshot first.")].sentenceJoined)
                }
            }
    }

    private func commit(_ prompt: RuleGroupPrompt) {
        let name = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch prompt {
        case .new:
            let g = model.addGroup(name: name, color: nextColor())
            model.select(.ruleGroup(g.id))
        case .rename(let g):
            guard var current = model.group(id: g.id) else { return }
            current.name = name
            model.updateGroup(current)
        }
    }

    private func nextColor() -> GroupColor {
        let used = model.groups.map(\.color)
        return GroupColor.allCases.first { !used.contains($0) } ?? GroupColor.allCases[model.groups.count % GroupColor.allCases.count]
    }
}
