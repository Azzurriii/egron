import AppKit
import EgronCore
import Foundation
import LocalAuthentication

extension AppModel {
    /// The signed tool can be invoked by any script. Ask the owner in the running app for each change.
    public func performCommand(_ command: CLIChange) async -> CLIReply {
        await performCommand(command, reviewImport: Self.reviewImport) { reason in
            let context = LAContext()
            return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
        }
    }

    func performCommand(_ command: CLIChange, reviewImport: (String) -> Bool = { _ in false },
                        authenticate: (String) async -> Bool) async -> CLIReply {
        guard let session = commandSession, isLoaded, !persistenceUnavailable else {
            return CLIReply(1, "Egron is not ready to save changes.")
        }
        guard !commandInProgress else { return CLIReply(1, "Another command is in progress.") }
        commandInProgress = true
        defer { commandInProgress = false }

        // Keep the approval tied to the configuration it was requested for. Traffic counters can change.
        let revision = analysisRevision, previousProfiles = profiles, previousMode = mode
        let profileID = activeProfileID, pro = isPro
        func listVersions() -> [ListVersion] { blocklists.map { ListVersion($0) } }
        let lists = listVersions()
        let request: CommandRequest
        do { request = try prepare(command) }
        catch let error as CommandError { return CLIReply(1, error.message) }
        catch { return CLIReply(1, "Invalid rules archive.") }

        if let preview = request.preview {
            guard !Task.isCancelled, reviewImport(preview) else {
                return CLIReply(3, "Rules import cancelled.")
            }
        }
        guard !Task.isCancelled, await authenticate("Approve a command-line request to \(request.reason).") else {
            return CLIReply(3, "Device owner authentication required.")
        }
        guard !Task.isCancelled, session == commandSession, !persistenceUnavailable, isPro == pro,
              revision == analysisRevision, previousProfiles == profiles, previousMode == mode,
              profileID == activeProfileID, lists == listVersions() else {
            return CLIReply(1, "The request expired or Egron changed during authentication. Try again.")
        }
        let reply = request.apply()
        // The model publishes optimistically. Wait for all queued saves without implying filter acknowledgement.
        await withCheckedContinuation { persist(.barrier($0)) }
        guard !persistenceUnavailable else {
            return CLIReply(1, "The change may be active, but Egron could not confirm it was saved.")
        }
        return reply
    }

    private struct ListVersion: Equatable {
        let version: BlocklistVersion
        let enabled: Bool
        let source: BlocklistSource
        init(_ list: Blocklist) {
            version = list.version; enabled = list.isEnabled; source = list.source
        }
    }

    private struct CommandRequest {
        let reason: String
        var preview: String? = nil
        let apply: () -> CLIReply
    }

    private struct CommandError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    // Preserve both the executable name and the start of a path, or the suffix of a long domain.
    // Bound scalars, since a single grapheme can contain arbitrarily many combining marks.
    private func promptValue(_ value: String) -> String {
        let scalars = value.unicodeScalars
        let unsafe = CharacterSet.controlCharacters.union(.newlines).union(CharacterSet(charactersIn: "“”"))
        func clean(_ slice: String.UnicodeScalarView.SubSequence) -> String {
            String(String.UnicodeScalarView(slice.map { unsafe.contains($0) ? "�" : $0 }))
        }
        if scalars.prefix(81).count > 80 {
            return "“\(clean(scalars.prefix(36)))[…]\(clean(scalars.suffix(40)))”"
        }
        return "“\(clean(scalars[...]))”"
    }

    private func ruleScope(_ rule: Rule) -> String {
        let condition = rule.condition
        let identity: String
        switch condition.app {
        case .any: identity = "all apps"
        case .appleServices: identity = "Apple services"
        case .group(let id): identity = "app group \(id)"
        case .app(let ref):
            switch ref.identifyBy {
            case .signature:
                identity = "\(promptValue(ref.bundleID ?? "")) (team \(promptValue(ref.teamID ?? "Apple")))"
            case .path:
                let scope = ref.appleSigningID.map { "Apple signed \(promptValue($0))" } ?? (ref.pinnedHash == nil ? "any build" : "pinned build")
                identity = "\(promptValue(ref.path ?? "")) (\(scope))"
            }
        }
        let priority = rule.isPriority ? "priority " : ""
        let network = "\(condition.direction.title), protocol \(condition.transport.title), port \(condition.port.title)"
        let interface = condition.interface == .any ? "" : ", interface \(promptValue(condition.interface.title))"
        return "\(priority)\(rule.action.title) rule for \(identity), \(promptValue(condition.server.phrase)), \(network)\(interface)"
    }

    private static func reviewImport(_ details: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Review command-line rule import"
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 480, height: 300)
        guard let text = scroll.documentView as? NSTextView else { return false }
        text.isEditable = false
        text.font = .systemFont(ofSize: NSFont.systemFontSize)
        text.string = details
        alert.accessoryView = scroll
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func importPreview(_ additions: RulesArchive, total: Int) -> String {
        let priority = additions.rules.count(where: { $0.isPriority })
        let broad = additions.rules.count(where: {
            $0.action == .allow && $0.condition.app == .any && $0.condition.server == .any
        })
        var lines = [
            "Rules to add: \(additions.rules.count), skipped: \(total - additions.rules.count)",
            "Priority rules: \(priority)",
            "Allow rules for all apps and servers: \(broad)"
        ]
        for group in additions.groups {
            lines.append("New rule group: \(promptValue(group.name)) (\(group.isEnabled ? "enabled" : "disabled"))")
        }
        for group in additions.appGroups {
            lines.append("New app group: \(promptValue(group.name)) (\(group.id)), members: \(group.members.count)")
        }
        let destinations = Dictionary((groups + additions.groups).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        for rule in additions.rules {
            let name = promptValue(destinations[rule.groupID] ?? rule.groupID.uuidString)
            let state = rule.isEnabled ? "Enabled" : "Disabled"
            let schedule = rule.schedule == nil ? "" : ", scheduled"
            lines.append("\n\(name): \(state), \(rule.lifetime.title)\(schedule)\n\(ruleScope(rule))")
        }
        return lines.joined(separator: "\n")
    }

    private func prepare(_ command: CLIChange) throws -> CommandRequest {
        switch command {
        case .mode(let mode):
            return CommandRequest(reason: "set the firewall mode to \(mode.title)") {
                self.setMode(mode)
                return CLIReply(0, "Mode saved.")
            }
        case .activateProfile(let name):
            let matches = profiles.filter { $0.name == name }
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  matches.count == 1, let profile = matches.first else {
                throw CommandError("Expected exactly one profile with this name.")
            }
            return CommandRequest(reason: "activate profile \(promptValue(profile.name)) (\(profile.id)) in \(profile.mode.title) mode") {
                self.switchProfile(profile.id)
                return CLIReply(0, "Active profile saved.")
            }
        case .removeRule(let id):
            guard let target = rule(id: id), !isSubscribed(target) else { throw CommandError("Rule not found.") }
            return CommandRequest(reason: "remove the \(ruleScope(target)) (\(id))") {
                self.deleteRule(id) ? CLIReply(0, "Rule removed.") : CLIReply(1, "Rule not found.")
            }
        case .setRuleEnabled(let id, let enabled):
            guard let target = rule(id: id), !isSubscribed(target) else { throw CommandError("Rule not found.") }
            return CommandRequest(reason: "\(enabled ? "enable" : "disable") the \(ruleScope(target)) (\(id))") {
                self.setRuleEnabled(id, enabled)
                return CLIReply(0, "Rule state saved.")
            }
        case .setBlocklistEnabled(let id, let enabled):
            guard let list = blocklists.first(where: { $0.id == id }) else { throw CommandError("Blocklist not found.") }
            return CommandRequest(reason: "\(enabled ? "enable" : "disable") global blocklist \(promptValue(list.name)) (\(id))") {
                if list.isEnabled != enabled { self.toggleBlocklist(id) }
                return CLIReply(0, "Global blocklist state saved.")
            }
        case .addRule(var rule):
            guard self.rule(id: rule.id) == nil else { throw CommandError("Rule ID already exists.") }
            guard group(id: rule.groupID) != nil, !isSubscribed(rule) else { throw CommandError("Rule group not found.") }
            if rule.schedule != nil, !isPro { throw CommandError("Scheduled rules require Egron Pro.") }
            if let id = rule.exceptionForBlocklistID {
                guard let list = blocklists.first(where: { $0.id == id }), rule.action == .allow else {
                    throw CommandError("Invalid blocklist exception.")
                }
                guard list.isBuiltIn || isPro else { throw CommandError("This exception requires Egron Pro.") }
            }
            if case .until(let expiry) = rule.lifetime, expiry <= clock() { throw CommandError("Rule expired.") }
            try validateCommandRule(rule, applicationGroups: Set(appGroups.map(\.id)))
            rule.matchCount = 0
            rule.lastMatchedAt = nil
            return CommandRequest(reason: "add a \(ruleScope(rule))") {
                if case .until(let expiry) = rule.lifetime, expiry <= self.clock() { return CLIReply(1, "Rule expired.") }
                rule.createdAt = self.clock()
                guard let added = self.addRule(rule) else { return CLIReply(1, "Could not create the rule.") }
                return CLIReply(0, "Added rule \(added.id).")
            }
        case .importRules(let data):
            guard isPro else { throw CommandError("Rules import requires Egron Pro.") }
            let archive = try RulesArchive.decode(data)
            let applicationGroups = Set(archive.appGroups.map(\.id))
            guard archive.version == RulesArchive.currentVersion,
                  applicationGroups.count == archive.appGroups.count,
                  Set(archive.groups.map(\.id)).count == archive.groups.count,
                  Set(archive.rules.map(\.id)).count == archive.rules.count,
                  archive.appGroups.allSatisfy({ $0.members.allSatisfy { validIdentity($0) } }) else {
                throw CommandError("Invalid archive version, identifiers or application groups.")
            }
            for rule in archive.rules {
                // Leave headroom for the app's live counter increments.
                guard (0...Int.max / 2).contains(rule.matchCount) else { throw CommandError("Invalid match count.") }
                try validateCommandRule(rule, applicationGroups: applicationGroups)
            }
            let additions = mergeAdditions(archive)
            let total = archive.rules.count
            let preview = importPreview(additions, total: total)
            return CommandRequest(reason: "add the reviewed firewall rules (\(additions.rules.count))", preview: preview) {
                let result = self.applyMerge(additions, total: total)
                return CLIReply(0, "Added \(result.addedRules) rules, skipped \(result.skippedRules).")
            }
        }
    }

    private func validIdentity(_ ref: AppRef) -> Bool {
        switch ref.identifyBy {
        case .path: ref.path?.hasPrefix("/") == true
        case .signature: ref.bundleID?.isEmpty == false && ref.isUnpinned
        }
    }

    private func validateCommandRule(_ rule: Rule, applicationGroups: Set<UUID>) throws {
        let invalid = CommandError("Invalid rule conditions.")
        guard validate(rule).isEmpty else { throw invalid }
        if case .group(let id) = rule.condition.app, !applicationGroups.contains(id) { throw invalid }
        if case .app(let ref) = rule.condition.app {
            guard validIdentity(ref) else { throw invalid }
        } else if rule.lifetime == .untilQuit { throw invalid }
        if case .range(0, _) = rule.condition.port { throw invalid }
        if case .named(let name) = rule.condition.interface, name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw invalid
        }
        switch rule.condition.server {
        case .host(let name), .domain(let name):
            if IPAddress(name) != nil || CIDR(name) != nil { throw invalid }
        default: break
        }
    }
}
