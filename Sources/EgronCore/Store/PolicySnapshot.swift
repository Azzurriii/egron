import Foundation

/// Local firewall policy only. Never imported from a file or sent to the extension.
public struct PolicySnapshot: Codable, Sendable {
    public var rules: [Rule]
    public var groups: [RuleGroup]
    public var appGroups: [AppGroup]
    public var profiles: [Profile]
    public var activeProfileID: UUID?
    public var mode: OperatingMode
    public var blocklists: [Blocklist]

    public init(rules: [Rule], groups: [RuleGroup], appGroups: [AppGroup], profiles: [Profile],
                activeProfileID: UUID?, mode: OperatingMode, blocklists: [Blocklist]) {
        self.rules = rules
        self.groups = groups
        self.appGroups = appGroups
        self.profiles = profiles
        self.activeProfileID = activeProfileID
        self.mode = mode
        self.blocklists = blocklists
    }

    mutating func removeTransientData(at now: Date) {
        rules.removeAll { rule in
            switch rule.lifetime {
            case .untilQuit, .untilLogout, .untilRestart: true
            case .forever, .until: rule.lifetime.isExpired(at: now)
            }
        }
        for i in rules.indices {
            rules[i].matchCount = 0
            rules[i].lastMatchedAt = nil
        }
        for i in blocklists.indices { blocklists[i].blockedToday = 0 }
    }

    func validate() throws {
        func unique<T: Identifiable>(_ items: [T]) -> Bool { Set(items.map(\.id)).count == items.count }
        let ids = Set(groups.map(\.id))
        let subscriptions = groups.compactMap { $0.subscription?.url } + blocklists.compactMap(\.remoteURL)
        guard unique(groups), unique(rules), unique(appGroups), unique(profiles), unique(blocklists),
              profiles.contains(where: { $0.id == activeProfileID }), profiles.filter(\.isFallback).count == 1,
              rules.allSatisfy({ ids.contains($0.groupID) && RuleValidator.validate($0).isEmpty }),
              blocklists.allSatisfy({ $0.ruleGroupID.map(ids.contains) ?? true }),
              subscriptions.allSatisfy({ BlocklistDownload.subscriptionURL($0.absoluteString) == $0 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
}

public struct PolicySnapshotInfo: Identifiable, Sendable {
    public let id: String
    public let created: Date
    public let name: String?
    public let rules: Int
}
