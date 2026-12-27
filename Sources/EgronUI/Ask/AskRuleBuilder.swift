#if EGRON_ASK_DEV
import SwiftUI
import FoundationModels
import EgronCore

@available(macOS 26, *)
@Generable
nonisolated struct RuleProposal {
    @Generable enum Action { case allow, deny, ask, unsupported }
    @Generable enum Server { case host, domain, address, unspecified }
    @Generable enum Timing { case always, scheduled, unclear }
    @Generable enum Lifetime { case forever, quit, logout, restart }
    var action: Action
    @Guide(description: "Exact single application or application group name copied from request")
    var application: String?
    var server: Server
    var destination: String?
    var port: Int?
    var endPort: Int?
    @Guide(description: "tcp, udp, icmp or any")
    var transport: String
    @Guide(description: "outgoing, incoming or both. Default outgoing")
    var direction: String
    @Guide(description: "wifi, ethernet, vpn or loopback only if requested")
    var interface: String?
    var lifetime: Lifetime
    var timing: Timing
    @Guide(description: "Scheduled days, 1 Sunday to 7 Saturday. Weekdays 2 to 6")
    var days: [Int]?
    @Guide(description: "Start minute after midnight. 18:00 is 1080")
    var start: Int?
    @Guide(description: "End minute after midnight. Use 0 for midnight")
    var end: Int?

    @MainActor func draft(group: UUID, question: String) throws -> RuleDraft {
        func invalid(_ message: String) -> DraftErrors { DraftErrors(messages: [message]) }
        let action: RuleAction
        switch self.action {
        case .allow: action = .allow
        case .deny: action = .deny
        case .ask: action = .ask
        case .unsupported: throw invalid("Describe a single firewall rule.")
        }
        var draft = RuleDraft(rule: Rule(action: action, condition: RuleCondition(), groupID: group))
        // An unresolved scope stays invalid until explicitly completed.
        draft.appKind = .app
        draft.serverKind = .host
        guard let transport = TransportMatcher(rawValue: transport),
              let direction = DirectionMatcher(rawValue: direction) else { throw invalid("Specify a protocol and direction.") }
        draft.direction = direction
        draft.transport = transport
        if let interface {
            guard let kind = NetworkInterface.Kind(rawValue: interface), kind != .other else { throw invalid("Specify the network interface.") }
            draft.interfaceKind = .kind
            draft.interfaceType = kind
        }
        if let destination, destination.utf8.count <= 253, !destination.isEmpty,
           question.localizedCaseInsensitiveContains(destination) {
            draft.serverText = destination
            switch server {
            case .host: draft.serverKind = .host
            case .domain: draft.serverKind = .domain
            case .address: draft.serverKind = .address
            case .unspecified: draft.serverText = ""
            }
        }
        if let port {
            guard (1...65535).contains(port) else { throw invalid("Enter a valid port.") }
            draft.portKind = .single
            draft.portText = String(port)
            if let endPort {
                guard (port...65535).contains(endPort) else { throw invalid("Enter a valid port range.") }
                draft.portKind = .range
                draft.portEndText = String(endPort)
            }
        } else if endPort != nil { throw invalid("Specify both ports.") }
        switch lifetime {
        case .forever: draft.lifetime = .forever
        case .quit: draft.lifetime = .untilQuit
        case .logout: draft.lifetime = .untilLogout
        case .restart: draft.lifetime = .untilRestart
        }
        let timeError = invalid("Specify the days and start and end times.")
        switch timing {
        case .unclear: throw timeError
        case .always:
            guard days == nil, start == nil, end == nil else { throw timeError }
        case .scheduled:
            guard let days, !days.isEmpty, days.count <= 7, days.allSatisfy(RuleSchedule.weekdayNumbers.contains),
                  let start, let end, (0..<1440).contains(start), (0..<1440).contains(end) else { throw timeError }
            draft.isScheduled = true
            draft.weekdays = Set(days)
            draft.startTime = RuleDraft.time(minutes: start)
            draft.endTime = RuleDraft.time(minutes: end)
        }
        return draft
    }
}

struct RuleTarget: Identifiable {
    let name: String
    let id: String
    let matcher: AppMatcher

    static func choices(_ model: AppModel) -> [Self] {
        let apps = model.ledger.apps.values.map {
            Self(name: $0.name, id: $0.id, matcher: .app($0.ref()))
        }
        let groups = model.appGroups.map { Self(name: $0.name, id: $0.id.uuidString, matcher: .group($0.id)) }
        return (apps + groups).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func match(_ name: String?, in choices: [Self], question: String) -> AppMatcher? {
        guard let name, !name.isEmpty, question.localizedCaseInsensitiveContains(name) else { return nil }
        let matches = choices.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        return matches.count == 1 ? matches[0].matcher : nil
    }
}

@available(macOS 26, *)
struct AskRuleBuilder: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var draft: RuleDraft?
    @State private var target: AppMatcher?
    @State private var picking = false
    @State private var running = false
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Describe a Rule").font(.title2)
            TextField("What should the rule do?", text: $question, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder).disabled(running)
                .onChange(of: question) { draft = nil; target = nil; errorText = nil }
            if let draft = Binding($draft) {
                Picker("Application", selection: $target) {
                    Text("Choose an application or group").tag(AppMatcher?.none)
                    Text("Any application").tag(Optional(AppMatcher.any))
                    ForEach(RuleTarget.choices(model)) { item in
                        Text("\(item.name) (\(item.id))").tag(Optional(item.matcher))
                    }
                    if case .app(let ref) = target, !RuleTarget.choices(model).contains(where: { $0.matcher == target }) {
                        Text(ref.name).tag(target)
                    }
                }
                Button("Choose Another Application…") { picking = true }
                    .popover(isPresented: $picking) {
                        AppPickerPopover { item in target = .app(item.ref()); picking = false }
                    }
                Picker("Server", selection: draft.serverKind) {
                    Text("Host").tag(RuleDraft.ServerKind.host)
                    Text("Domain").tag(RuleDraft.ServerKind.domain)
                    Text("IP or range").tag(RuleDraft.ServerKind.address)
                    Text("Any server").tag(RuleDraft.ServerKind.any)
                }
                if draft.wrappedValue.serverKind != .any {
                    TextField("Server", text: draft.serverText)
                }
            }
            if let errorText { Text(errorText).foregroundStyle(.secondary) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if running { ProgressView().controlSize(.small) }
                if draft == nil {
                    Button("Draft Rule") { running = true }.disabled(running || question.isEmpty)
                } else {
                    Button("Review in Rule Editor", action: review).disabled(target == nil)
                }
            }
        }
        .padding(22).frame(width: 500)
        .task(id: running) {
            guard running, model.canAsk, model.isPro else { return }
            defer { if !Task.isCancelled { running = false } }
            guard let group = model.defaultGroup else { errorText = "Create a rule group first."; return }
            errorText = nil
            do {
                let result = try await OnDeviceModel.answer(RuleProposal.self, instructions: """
                    Parse one firewall rule. For non-rules, multiple apps, multiple rules or unsupported constraints use unsupported.
                    Copy app and server literally. Leave missing fields nil. No schedule means always with nil days and times.
                    Unclear times mean unclear. After a time ends at midnight. Before a time starts at midnight.
                    No lifetime means forever. No transport means any. Use deny for block.
                    """, question: question, facts: [:])
                try Task.checkCancellation()
                draft = try result.draft(group: group.id, question: question)
                target = RuleTarget.match(result.application, in: RuleTarget.choices(model), question: question)
            } catch let errors as DraftErrors { errorText = errors.messages.joined(separator: "\n") }
            catch { if !Task.isCancelled { errorText = error.localizedDescription } }
        }
    }

    private func review() {
        guard model.canAsk, model.requirePro(.askWorkflows), var draft, let target else { return }
        switch target {
        case .app(let ref): draft.appKind = .app; draft.appRef = ref; draft.identifyBy = ref.identifyBy
        case .group(let id):
            guard model.requirePro(.appGroups), model.appGroups.contains(where: { $0.id == id }) else { return }
            draft.appKind = .group
            draft.appGroupID = id
        case .any: draft.appKind = .any
        case .appleServices: return
        }
        guard !draft.isScheduled || model.requirePro(.scheduledRules) else { return }
        switch draft.build() {
        case .failure(let errors): errorText = errors.messages.joined(separator: "\n")
        case .success(let rule):
            if let issue = model.validate(rule).first { errorText = issue; return }
            dismiss()
            model.openRuleEditor(RuleEditorRequest(rule: rule, isNew: true, context: "Draft from Ask Egron"))
        }
    }
}
#endif
