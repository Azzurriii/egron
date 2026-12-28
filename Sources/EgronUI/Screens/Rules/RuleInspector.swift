import SwiftUI
import EgronCore

extension RulesScreen {
    @ViewBuilder
    func inspectorContent(suggestions: [UUID: RuleSuggestionKind]) -> some View {
        let selected = orderedRules(selection)
        if selected.isEmpty {
            ContentUnavailableView("No Rule Selected", systemImage: "sidebar.trailing",
                                   description: Text("Select a rule to see how it works and how it is evaluated."))
        } else if selected.count == 1, let rule = selected.first {
            RuleInspector(rule: rule, suggestion: suggestions[rule.id],
                          onEdit: { model.presentRuleEditor(editing: rule) },
                          onDuplicate: { duplicate([rule.id]) },
                          onDelete: { requestDelete([rule.id]) })
                .disabled(model.isSubscribed(rule))
        } else {
            RuleSelectionInspector(rules: selected,
                                   onEnable: { setEnabled(selection, $0) },
                                   onDuplicate: { duplicate(selection) },
                                   onMove: { moveRules(selected.map(\.id), to: $0) },
                                   onDelete: { requestDelete(selection) })
                .disabled(selected.contains(where: { model.isSubscribed($0) }))
        }
    }
}

struct RuleInspector: View {
    @Environment(AppModel.self) private var model
    let rule: Rule
    let suggestion: RuleSuggestionKind?
    let onEdit: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    @State private var confirmSuggestionDelete = false

    private var group: RuleGroup? { model.group(id: rule.groupID) }
    /// For an app identified by path: whether the rule is tied to the build seen when it was made.
    private var pathIdentity: String? {
        guard case .app(let ref) = rule.condition.app, ref.identifyBy == .path else { return nil }
        if ref.appleSigningID != nil { return String(localized: "Apple software at this path") }
        return ref.pinnedHash == nil ? String(localized: "Any program at this path") : String(localized: "Only the build seen when the rule was made")
    }
    private var sentence: String { RuleSentence.make(rule, appGroups: model.appGroups) }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    if let group {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Theme.color(for: group.color)).frame(width: 8, height: 8).accessibilityHidden(true)
                            Text(group.isEnabled ? group.name : String(localized: "\(group.name) (off)", comment: "A rule group that is turned off.")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    Text(model.ruleTitle(rule)).font(.headline).textSelection(.enabled)
                    Text(sentence).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Picker("Action", selection: Binding(get: { rule.action }, set: { model.setRuleAction(rule.id, $0) })) {
                    ForEach(RuleAction.allCases) { Text($0.localizedTitle).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Enabled", isOn: Binding(get: { rule.isEnabled }, set: { model.setRuleEnabled(rule.id, $0) }))
                Toggle("Priority rule", isOn: Binding(get: { rule.isPriority }, set: { model.setRulePriority(rule.id, $0) }))
            }

            Section("Application") {
                HStack(spacing: Theme.Spacing.m) {
                    appIcon
                    VStack(alignment: .leading, spacing: 1) {
                        Text(RuleText.appName(rule.condition.app, appGroups: model.appGroups)).fontWeight(.semibold)
                        Text(RuleText.identity(rule.condition.app, appGroups: model.appGroups)).font(.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                if let identity = pathIdentity { LabeledContent("Program", value: identity) }
            }

            Section("Connection") {
                LabeledContent("Server") { Text(serverText).font(.callout).textSelection(.enabled) }
                if rule.condition.app == .appleServices {
                    Toggle("Only Apple domains", isOn: Binding(get: { rule.condition.server == .appleDomains },
                                                               set: { model.setOnlyAppleDomains(rule.id, $0) }))
                        .disabled(!model.canLimitToAppleDomains(rule))
                }
                LabeledContent("Port and protocol", value: RuleText.port(rule.condition))
                LabeledContent("Direction", value: rule.condition.direction.accessibilityTitle)
                LabeledContent("Interface", value: rule.condition.interface.localizedTitle)
            }

            Section("Scope") {
                LabeledContent("When", value: rule.schedule.map { RuleText.schedule($0) } ?? String(localized: "Always"))
                if let schedule = rule.schedule {
                    LabeledContent("Now") {
                        ScheduleStatus(rule: rule, schedule: schedule, isInert: !rule.isEnabled || !(group?.isEnabled ?? false))
                    }
                }
                LabeledContent("Expires", value: rule.lifetime == .forever ? String(localized: "Expires.Never", defaultValue: "Never", comment: "When a rule expires: it does not.") : rule.lifetime.localizedTitle)
                if case .until = rule.lifetime { LabeledContent("Time left") { LifetimeText(lifetime: rule.lifetime) } }
                if let group { LabeledContent("Profiles", value: model.profileSummary(for: group)) }
                if let id = rule.exceptionForBlocklistID, let list = model.blocklists.first(where: { $0.id == id }) {
                    LabeledContent("Exception for", value: list.name)
                }
            }

            if !rule.notes.isEmpty {
                Section("Notes") { Text(rule.notes).font(.callout).textSelection(.enabled) }
            }

            if rule.condition.app == .appleServices {
                Section("Matched processes") {
                    let matches = model.processesMatched(by: rule.id)
                    if matches.isEmpty {
                        Text("No recorded connections").foregroundStyle(.secondary)
                    }
                    ForEach(matches) { match in
                        HStack(spacing: Theme.Spacing.s) {
                            AppIconTile(app: match.app, size: 20)
                            Text(match.app.name).lineLimit(1).truncationMode(.middle).help(match.app.path)
                            Spacer(minLength: Theme.Spacing.s)
                            Text([String(localized: "\(match.connections) connections"), TimeText.ago(match.lastSeen)].commaJoined)
                                .font(.callout).foregroundStyle(.secondary).tabularNumbers().lineLimit(1)
                        }
                    }
                }
                Section("Not included") {
                    ForEach(Self.appleServicesExclusions, id: \.0) { name, reason in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name)
                            Text(reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }

            Section("How this rule is evaluated") {
                Text(model.explanation(for: rule)).font(.callout).fixedSize(horizontal: false, vertical: true)
                if let suggestion { suggestionRow(suggestion) }
            }

            Section("Activity") {
                Grid(horizontalSpacing: Theme.Spacing.m) {
                    GridRow {
                        let stats = model.stats(for: rule)
                        stat("Matches", Formatting.count(stats.count))
                        stat("Last match", TimeText.ago(stats.lastMatch))
                        stat("Created", TimeText.shortDate(rule.createdAt))
                    }
                }
            }

            Section {
                HStack {
                    Button("Edit…", action: onEdit)
                    Button("Duplicate", action: onDuplicate)
                    Spacer()
                    Button("Delete…", role: .destructive, action: onDelete)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Delete this rule?", isPresented: $confirmSuggestionDelete, titleVisibility: .visible) {
            Button("Delete Rule", role: .destructive) { model.deleteRule(rule.id) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("“\(model.ruleTitle(rule))” will be removed. This can’t be undone.") }
    }

    private var serverText: String {
        let server = rule.condition.server
        func labeled(_ value: String) -> String {
            String(localized: "\(server.localizedKindTitle): \(value)", comment: "A label and its value: “Domain: apple.com”.")
        }
        if server == .appleDomains { return AppleServices.domains.namesJoined }
        if case .country(let codes) = server { return labeled(CountryNames.names(codes).namesJoined) }
        return labeled(server.localizedPhrase)
    }

    /// What `AppleServices.contains` leaves out, and why; those follow the operating mode like any other software.
    static let appleServicesExclusions: [(String, String)] = [
        ("nsurlsessiond", String(localized: "Included only for Apple domains: it runs background downloads and uploads for any app, so an app you deny could send through it")),
        (String(localized: "Apps"), String(localized: "Safari, Mail, Messages and every other app, with their widgets")),
        (String(localized: "Web content"), String(localized: "WebKit networking, which carries the traffic of Safari and every app that shows web pages")),
        (String(localized: "Command line tools"), String(localized: "curl, ssh and anything else in a bin folder")),
        (String(localized: "Script interpreters"), String(localized: "Ruby, Perl, Python, Tcl and JavaScriptCore")),
        (String(localized: "Servers and relays"), String(localized: "sshd, httpd, postfix and others that connect for someone else")),
        (String(localized: "Developer tools"), String(localized: "Xcode tools and Simulator runtimes")),
    ]

    @ViewBuilder private var appIcon: some View {
        switch rule.condition.app {
        case .app(let ref): AppIconTile(ref: ref, size: 32)
        case .any: Image(systemName: "app.dashed").font(.title2).frame(width: 32, height: 32).foregroundStyle(.secondary).accessibilityHidden(true)
        case .group: Image(systemName: "square.stack.3d.up").font(.title2).frame(width: 32, height: 32).foregroundStyle(.secondary).accessibilityHidden(true)
        case .appleServices: Image(systemName: "lock.shield.fill").font(.title2).frame(width: 32, height: 32).foregroundStyle(Theme.accent).accessibilityHidden(true)
        }
    }

    private func stat(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.semibold)).tabularNumbers().lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func suggestionRow(_ kind: RuleSuggestionKind) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack { TagLabel(verbatim: kind.localizedTag, tone: kind.tone); Text("Tidy Up suggestion").font(.caption).foregroundStyle(.secondary) }
            HStack {
                if rule.isEnabled { Button("Turn Off") { model.setRuleEnabled(rule.id, false) } }
                Button("Delete…", role: .destructive) { confirmSuggestionDelete = true }
            }
        }
    }
}

struct RuleSelectionInspector: View {
    @Environment(AppModel.self) private var model
    let rules: [Rule]
    let onEnable: (Bool) -> Void
    let onDuplicate: () -> Void
    let onMove: (RuleGroup) -> Void
    let onDelete: () -> Void

    var body: some View {
        Form {
            Section {
                Text("\(rules.count) rules selected").font(.headline)
                LabeledContent("Allow", value: Formatting.count(rules.filter { $0.action == .allow }.count))
                LabeledContent("Deny", value: Formatting.count(rules.filter { $0.action == .deny }.count))
                LabeledContent("Ask", value: Formatting.count(rules.filter { $0.action == .ask }.count))
                LabeledContent("Turned off", value: Formatting.count(rules.filter { !$0.isEnabled }.count))
                LabeledContent("Matches", value: Formatting.count(rules.reduce(0) { $0 + model.stats(for: $1).count }))
            }
            .tabularNumbers()
            Section("Actions") {
                HStack {
                    Button("Turn On") { onEnable(true) }.disabled(rules.allSatisfy(\.isEnabled))
                    Button("Turn Off") { onEnable(false) }.disabled(rules.allSatisfy { !$0.isEnabled })
                }
                Menu("Move to Group") {
                    ForEach(model.groups.filter { $0.subscription == nil }) { group in
                        Button(group.name) { onMove(group) }.disabled(rules.allSatisfy { $0.groupID == group.id })
                    }
                }
                Button("Duplicate", action: onDuplicate)
                Button("Delete…", role: .destructive, action: onDelete)
            }
        }
        .formStyle(.grouped)
    }
}
