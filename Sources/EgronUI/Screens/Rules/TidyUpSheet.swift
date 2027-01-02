import SwiftUI
import EgronCore

/// Housekeeping suggestions for review; every change is an explicit button, and deleting asks for confirmation.
struct TidyUpSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onReveal: (UUID) -> Void

    @State private var checked: Set<UUID> = []
    @State private var confirmDelete = false
    @State private var singleDelete: Rule?

    private var suggestions: [RuleSuggestion] { model.ruleSuggestions }

    private func rule(_ s: RuleSuggestion) -> Rule? { model.rule(id: s.ruleID) }

    private var checkedRules: [Rule] {
        suggestions.compactMap { checked.contains($0.ruleID) ? rule($0) : nil }
    }

    /// Checked rules for a program that changed since the rule was made.
    private var checkedChangedIDs: [UUID] {
        suggestions.filter { $0.kind == .programChanged && checked.contains($0.ruleID) }.map(\.ruleID)
    }

    private func update(_ ids: [UUID]) {
        for id in ids { model.repinRuleToProgramOnDisk(id) }
    }

    var body: some View {
        let all = suggestions
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("Tidy Up").font(.title2.weight(.semibold))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Spacing.l)

            Divider()

            if all.isEmpty {
                ContentUnavailableView("Nothing to Tidy", systemImage: "checkmark.seal",
                                       description: Text("No redundant, unused or orphaned rules were found."))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach([RuleSuggestionKind.programChanged, .redundant, .appMissing, .unused], id: \.self) { kind in
                        let items = all.filter { $0.kind == kind }
                        if !items.isEmpty {
                            Section {
                                ForEach(items) { item in
                                    if let r = rule(item) { row(r, kind: kind) }
                                }
                            } header: {
                                HStack {
                                    Text(sectionTitle(kind, count: items.count))
                                    Spacer()
                                    if kind == .programChanged, items.count > 1 {
                                        Button("Update All") { update(items.map(\.ruleID)) }.controlSize(.small)
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }

            Divider()

            HStack {
                Button(checked.count == all.count && !all.isEmpty ? "Select None" : "Select All") {
                    checked = checked.count == all.count ? [] : Set(all.map(\.ruleID))
                }
                .disabled(all.isEmpty)
                if !checked.isEmpty { Text("\(checked.count) selected").foregroundStyle(.secondary).tabularNumbers() }
                Spacer()
                Button("Update Selected") { update(checkedChangedIDs) }
                    .disabled(checkedChangedIDs.isEmpty)
                Button("Turn Off Selected") {
                    model.saveRecoveryPoint()
                    for r in checkedRules where r.isEnabled { model.setRuleEnabled(r.id, false) }
                }
                .disabled(checkedRules.allSatisfy { !$0.isEnabled })
                Button("Delete Selected…", role: .destructive) { confirmDelete = true }
                    .disabled(checked.isEmpty)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(Theme.Spacing.m)
        }
        .frame(minWidth: 620, idealWidth: 680, minHeight: 420, idealHeight: 520)
        .onChange(of: suggestions.map(\.id)) {
            let live = Set(suggestions.map(\.ruleID))
            checked = checked.intersection(live)
        }
        .confirmationDialog("Delete \(checkedRules.count) rules?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete \(checkedRules.count) Rules", role: .destructive) {
                model.saveRecoveryPoint()
                for r in checkedRules { model.deleteRule(r.id) }
                checked = []
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Egron saves a firewall snapshot first.") }
        .confirmationDialog("Delete this rule?", isPresented: Binding(get: { singleDelete != nil }, set: { if !$0 { singleDelete = nil } }),
                            titleVisibility: .visible, presenting: singleDelete) { r in
            Button("Delete Rule", role: .destructive) { model.deleteRule(r.id) }
            Button("Cancel", role: .cancel) {}
        } message: { r in Text("“\(model.ruleTitle(r))” will be removed. This can’t be undone.") }
    }

    private func sectionTitle(_ kind: RuleSuggestionKind, count: Int) -> String {
        switch kind {
        case .redundant: String(localized: "Redundant (\(count))")
        case .appMissing: String(localized: "App no longer installed (\(count))")
        case .unused: String(localized: "Unused for 90 days (\(count))")
        case .programChanged: String(localized: "Program changed (\(count))")
        }
    }

    private func detail(_ r: Rule, kind: RuleSuggestionKind) -> String {
        switch kind {
        case .redundant: return model.explanation(for: r)
        case .appMissing:
            if case .app(let ref) = r.condition.app { return String(localized: "“\(ref.name)” can’t be found on this Mac, so this rule can’t match anything.") }
            return String(localized: "The application can’t be found on this Mac.")
        case .unused:
            guard let last = r.lastMatchedAt else { return String(localized: "No connection has ever matched this rule.") }
            return [String(localized: "No connection has matched since \(TimeText.shortDate(last)).", comment: "The value is a date."),
                    String(localized: "Matched \(r.matchCount) times in total.")].sentenceJoined
        case .programChanged:
            if case .app(let ref) = r.condition.app {
                return String(localized: "“\(ref.name)” at this path is different code than when the rule was made, so the rule doesn’t apply to it. Update the rule only if you trust the new version.")
            }
            return String(localized: "The program at this path is different code than when the rule was made, so the rule doesn’t apply to it. Update the rule only if you trust the new version.")
        }
    }

    private func row(_ r: Rule, kind: RuleSuggestionKind) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            Toggle("Select", isOn: Binding(get: { checked.contains(r.id) }, set: { if $0 { checked.insert(r.id) } else { checked.remove(r.id) } }))
                .labelsHidden()
            RuleActionIcon(action: r.action).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Spacing.s) {
                    Text(model.ruleTitle(r)).fontWeight(.medium).lineLimit(2)
                    TagLabel(verbatim: kind.localizedTag, tone: kind.tone)
                }
                Text(detail(r, kind: kind)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Spacing.s)
            Button("Show") { onReveal(r.id); dismiss() }.controlSize(.small)
            if kind == .programChanged { Button("Update Rule") { model.repinRuleToProgramOnDisk(r.id) }.controlSize(.small) }
            if r.isEnabled { Button("Turn Off") { model.setRuleEnabled(r.id, false) }.controlSize(.small) }
            Button("Delete…", role: .destructive) { singleDelete = r }.controlSize(.small)
        }
        .padding(.vertical, 2)
    }
}
