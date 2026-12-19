import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor
@Suite("App commands") struct CommandTests {
    private func ready() -> AppModel {
        let model = AppModel.preview
        model.commandSession = UUID()
        return model
    }

    private func send(_ command: CLIChange, to model: AppModel) async -> Int32 {
        let reply = await model.performCommand(command, reviewImport: { _ in true }) { _ in true }
        return reply.code
    }

    @Test func requiresRunningAppAndFreshAuthentication() async {
        let model = AppModel.preview
        #expect(await send(.mode(.silentAllow), to: model) == 1)
        model.commandSession = UUID()
        let denied = await model.performCommand(.mode(.silentAllow)) { _ in false }
        #expect(denied.code == 3)
        #expect(model.mode == .alert)

        let stale = await model.performCommand(.mode(.silentAllow)) { _ in
            let concurrent = await send(.mode(.silentDeny), to: model)
            #expect(concurrent == 1)
            model.setMode(.silentDeny)
            return true
        }
        #expect(stale.code == 1)
        #expect(model.mode == .silentDeny)
        let stopped = await model.performCommand(.mode(.silentAllow)) { _ in
            await model.stop()
            return true
        }
        #expect(stopped.code == 1)
        #expect(model.mode == .silentDeny)
    }

    @Test func approvalShowsActualIdentityAndScope() async throws {
        let model = ready()
        let group = try #require(model.defaultGroup)
        let app = AppRef(name: "Untrusted label", bundleID: "org.example.app", teamID: "ABC123")
        let condition = RuleCondition(app: .app(app), server: .domain("example.org"), port: .single(443),
                                      transport: .tcp, direction: .outgoing)
        var rule = Rule(action: .allow, condition: condition, groupID: group.id, isPriority: true)
        var prompt = ""
        _ = await model.performCommand(.addRule(rule)) { prompt = $0; return false }
        for value in ["priority Allow", "org.example.app", "ABC123", "any server in example.org", "Outgoing", "TCP", "443"] {
            #expect(prompt.contains(value))
        }
        #expect(!prompt.contains("Untrusted label"))

        let path = "/tmp/\n\u{202E}" + String(repeating: "a", count: 500) + "/bin/actual"
        rule.condition = RuleCondition(app: .app(AppRef(name: "Tool", path: path, identifyBy: .path)))
        prompt = ""
        _ = await model.performCommand(.addRule(rule)) { prompt = $0; return false }
        #expect(prompt.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil)
        #expect(!prompt.contains("\u{202E}"))
        #expect(prompt.unicodeScalars.count < 300)
        for value in ["/tmp/", "[…]", "/bin/actual", "any build", "any server", "protocol Any", "port Any"] {
            #expect(prompt.contains(value))
        }
        #expect(model.rules.isEmpty)
    }

    @Test func freeChangesReachStore() async throws {
        let model = ready()
        model.license = .unlicensed
        let profile = model.addProfile(name: "Home")
        #expect(await send(.activateProfile("Home"), to: model) == 0)
        #expect(model.activeProfileID == profile.id)
        _ = model.addProfile(name: "Home")
        #expect(await send(.activateProfile("Home"), to: model) == 1)
        #expect(await send(.activateProfile("Missing"), to: model) == 1)
        #expect(await send(.mode(.silentDeny), to: model) == 0)
        let savedMode = try await model.store.setting(StoreKey.mode)
        #expect(savedMode == OperatingMode.silentDeny.rawValue)

        let group = try #require(model.defaultGroup)
        let rule = Rule(action: .deny, condition: RuleCondition(), groupID: group.id)
        #expect(await send(.addRule(rule), to: model) == 0)
        #expect(await send(.addRule(rule), to: model) == 1)
        for enabled in [false, false, true] {
            #expect(await send(.setRuleEnabled(rule.id, enabled), to: model) == 0)
            let snapshot = try await model.store.loadSnapshot()
            #expect(snapshot.rules.first { $0.id == rule.id }?.isEnabled == enabled)
        }
        #expect(await send(.removeRule(rule.id), to: model) == 0)
        #expect(await send(.removeRule(rule.id), to: model) == 1)
        let after = try await model.store.loadSnapshot()
        #expect(!after.rules.contains { $0.id == rule.id })

        let list = Blocklist(name: "Local", source: .imported(path: "/lists/local"))
        model.blocklists = [list]
        for enabled in [false, false, true] {
            #expect(await send(.setBlocklistEnabled(list.id, enabled), to: model) == 0)
            #expect(model.blocklists.first?.isEnabled == enabled)
        }
        #expect(await send(.setBlocklistEnabled(UUID(), false), to: model) == 1)
    }

    @Test func validatesBeforeApplyingAndChecksLicenseAgain() async throws {
        let model = ready()
        let group = try #require(model.defaultGroup)
        var rule = Rule(action: .allow, condition: RuleCondition(), groupID: UUID())
        #expect(await send(.addRule(rule), to: model) == 1)
        rule.groupID = group.id
        rule.condition.port = .range(0, 25)
        #expect(await send(.addRule(rule), to: model) == 1)
        rule.condition.port = .any
        rule.schedule = RuleSchedule(weekdays: [2], start: 360, end: 600)
        let changed = await model.performCommand(.addRule(rule)) { _ in
            model.license = .unlicensed
            return true
        }
        #expect(changed.code == 1)
        #expect(await send(.addRule(rule), to: model) == 1)
        let archive = try RulesArchive(groups: [group], rules: [rule]).encoded()
        #expect(await send(.importRules(archive), to: model) == 1)
        model.license = .notRequired
        let duplicate = try RulesArchive(groups: [group], rules: [rule, rule]).encoded()
        #expect(await send(.importRules(duplicate), to: model) == 1)
        #expect(await send(.importRules(Data()), to: model) == 1)
        #expect(model.rules.isEmpty)
        #expect(await send(.importRules(archive), to: model) == 0)
        #expect(await send(.importRules(archive), to: model) == 0)
        #expect(model.rules.map(\.id) == [rule.id])
    }

    @Test func importReviewsOnlyNewRulesAndResolvedGroupsBeforeAuthentication() async throws {
        let model = ready()
        let existing = try #require(model.defaultGroup)
        let known = try #require(model.addRule(Rule(action: .deny, condition: RuleCondition(), groupID: existing.id)))
        let sameName = RuleGroup(name: existing.name)
        let newGroup = RuleGroup(name: "Work\nRules")
        let allow = Rule(action: .allow, condition: RuleCondition(), groupID: sameName.id, isPriority: true)
        let deny = Rule(action: .deny, condition: RuleCondition(server: .domain("example.org")), groupID: newGroup.id)
        let archive = try RulesArchive(groups: [existing, sameName, newGroup], rules: [known, allow, deny]).encoded()
        var preview = ""
        let cancelled = await model.performCommand(.importRules(archive), reviewImport: {
            preview = $0
            return false
        }) { _ in
            Issue.record("Cancelled review reached authentication")
            return true
        }
        #expect(cancelled.code == 3)
        #expect(model.rules == [known])
        #expect(model.group(id: newGroup.id) == nil)
        for detail in ["Rules to add: 2, skipped: 1", "Priority rules: 1", "Allow rules for all apps and servers: 1",
                       existing.name, "Work�Rules", "priority Allow", "any server in example.org"] {
            #expect(preview.contains(detail))
        }
        let denied = await model.performCommand(.importRules(archive), reviewImport: { $0 == preview }) { _ in false }
        #expect(denied.code == 3)
        #expect(model.rules == [known])
        let approved = await model.performCommand(.importRules(archive), reviewImport: { $0 == preview }) { _ in true }
        #expect(approved.code == 0)
        #expect(model.rule(id: allow.id)?.groupID == existing.id)
        #expect(model.rule(id: deny.id)?.groupID == newGroup.id)
        #expect(model.rules.count == 3)
    }

    @Test func newExceptionsFollowTheListGate() async throws {
        let model = ready()
        model.license = .unlicensed
        let group = try #require(model.defaultGroup)
        let local = Blocklist(name: "Local", source: .imported(path: "/lists/local"))
        let builtIn = Blocklist(name: "Trackers", source: .builtIn(version: 1))
        model.blocklists = [local, builtIn]
        var rule = Rule(action: .allow, condition: RuleCondition(server: .domain("example.org")),
                        groupID: group.id, exceptionForBlocklistID: local.id)
        #expect(await send(.addRule(rule), to: model) == 1)
        rule.exceptionForBlocklistID = builtIn.id
        #expect(await send(.addRule(rule), to: model) == 0)
    }

    @Test func persistenceFailureSurvivesDismissedAlert() async throws {
        let model = ready()
        let group = try #require(model.defaultGroup)
        // Enqueue a write that JSONEncoder cannot encode, before the command's save barrier.
        let invalid = Rule(action: .deny, condition: RuleCondition(),
                           createdAt: Date(timeIntervalSince1970: .infinity), groupID: group.id)
        let result = await model.performCommand(.mode(.silentDeny)) { _ in
            model.persist(.rules([invalid]))
            return true
        }
        #expect(result.code == 1)
        #expect(model.persistenceUnavailable)
        model.lastError = nil
        #expect(await send(.mode(.silentAllow), to: model) == 1)
        #expect(model.mode != .silentAllow)
    }
}
