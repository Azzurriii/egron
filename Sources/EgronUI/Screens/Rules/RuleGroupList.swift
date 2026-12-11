import SwiftUI
import EgronCore

/// Source list of the Rules screen; rules can be dropped onto a group row to move them there.
struct RuleGroupList: View {
    @Environment(AppModel.self) private var model
    @Binding var scope: RulesScope
    let ruleCounts: [UUID: Int]
    let totalCount: Int
    let onNewGroup: () -> Void
    let onRename: (RuleGroup) -> Void
    let onDelete: (RuleGroup) -> Void
    let onDropRules: ([UUID], RuleGroup) -> Void

    @State private var dropTarget: UUID?

    private var sortedGroups: [RuleGroup] {
        model.groups.sorted { $0.sortOrder != $1.sortOrder ? $0.sortOrder < $1.sortOrder : $0.name < $1.name }
    }

    var body: some View {
        List(selection: Binding<RulesScope?>(get: { scope }, set: { if let new = $0 { scope = new } })) {
            Label {
                HStack { Text("All Rules"); Spacer(); countText(totalCount) }
            } icon: {
                Image(systemName: "list.bullet.rectangle")
            }
            .tag(RulesScope.all)

            Section("Groups") {
                ForEach(sortedGroups) { group in
                    row(for: group).tag(RulesScope.group(group.id))
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if model.groups.isEmpty {
                ContentUnavailableView("No Groups", systemImage: "folder", description: Text("Groups keep related rules together and can be turned on per profile."))
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button(action: onNewGroup) { Label("New Rule Group", systemImage: "plus") }
                .buttonStyle(.borderless)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Spacing.m).padding(.vertical, Theme.Spacing.s)
                .help("Create a rule group")
        }
    }

    private func countText(_ n: Int) -> some View {
        Text("\(n)").font(.caption).foregroundStyle(.secondary).tabularNumbers()
    }

    private func row(for group: RuleGroup) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Theme.color(for: group.color)).frame(width: 9, height: 9).accessibilityHidden(true)
            Text(group.name).lineLimit(1)
            Spacer(minLength: 4)
            countText(ruleCounts[group.id] ?? 0)
            Toggle("Group enabled", isOn: Binding(get: { group.isEnabled }, set: { model.setGroupEnabled(group.id, $0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                .help(group.isEnabled ? "Turn this group off" : "Turn this group on")
        }
        .opacity(group.isEnabled ? 1 : 0.55)
        .padding(.vertical, 1)
        .listRowBackground(dropTarget == group.id ? Theme.accent.opacity(0.25) : Color.clear)
        .dropDestination(for: String.self) { payloads, _ in
            let ids = RuleDrag.ids(from: payloads)
            guard !ids.isEmpty else { return false }
            onDropRules(ids, group)
            return true
        } isTargeted: { targeted in
            if targeted { dropTarget = group.id } else if dropTarget == group.id { dropTarget = nil }
        }
        .contextMenu {
            Button("Rename…", systemImage: "pencil") { onRename(group) }
            Menu("Color", systemImage: "paintpalette") {
                Picker("Color", selection: Binding(get: { group.color }, set: { color in
                    var g = group; g.color = color; model.updateGroup(g)
                })) {
                    ForEach(GroupColor.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.inline)
            }
            Button(group.isEnabled ? "Turn Off" : "Turn On", systemImage: "poweroff") { model.setGroupEnabled(group.id, !group.isEnabled) }
            if group.id == AppleServices.groupID, let rule = model.rule(id: AppleServices.ruleID), model.canLimitToAppleDomains(rule) {
                Toggle("Only Apple Domains", isOn: Binding(get: { rule.condition.server == .appleDomains },
                                                           set: { model.setOnlyAppleDomains(rule.id, $0) }))
            }
            Divider()
            Button("Delete Group…", systemImage: "trash", role: .destructive) { onDelete(group) }
        }
        .accessibilityElement(children: .contain)
    }
}
