import Foundation
import Testing
@testable import EgronCore
@testable import EgronUI

/// The per-application grouping of the rules list: one block per app, which names it once.
@MainActor
@Suite("Rules grouped by application") struct RulesSectionTests {

    private func row(_ app: AppMatcher, name: String, rule: String = "rule") -> RuleRow {
        let rule = Rule(name: rule, action: .allow, condition: RuleCondition(app: app), groupID: UUID())
        return RuleRow(rule: rule, groupName: "g", groupColor: .blue, groupIsEnabled: true,
                       appName: name, serverText: "", portText: "", lifetimeText: "", suggestion: nil)
    }

    private func appRef(_ bundleID: String) -> AppRef {
        AppRef(name: bundleID, bundleID: bundleID, identifyBy: .signature)
    }

    @Test func eachAppIsOneBlockNamedOnItsFirstRow() {
        let grouped = RuleRow.grouped(byApplication: [
            row(.app(appRef("com.b")), name: "Beta", rule: "b1"),
            row(.app(appRef("com.a")), name: "Alpha", rule: "a1"),
            row(.any, name: "Any app", rule: "x"),
            row(.app(appRef("com.b")), name: "Beta", rule: "b2"),
        ])
        #expect(grouped.map(\.rule.name) == ["x", "a1", "b1", "b2"])
        #expect(grouped.map { $0.group?.isFirst } == [true, true, true, false])
    }

    @Test func anApplicationWithOneRuleIsAnOrdinaryRow() {
        let key = AppBlock.key(for: .app(appRef("com.a")))
        let grouped = RuleRow.grouped(byApplication: [row(.app(appRef("com.a")), name: "Alpha", rule: "a1")], collapsed: [key])
        #expect(grouped.map(\.rule.name) == ["a1"] && grouped[0].group?.isSingle == true && grouped[0].group?.isShaded == false)
    }

    @Test func placedApplicationsComeFirstInTheirOrder() {
        let rows = [row(.any, name: "Any app", rule: "x"), row(.app(appRef("com.a")), name: "Alpha", rule: "a"),
                    row(.app(appRef("com.s")), name: "Steam", rule: "s")]
        let grouped = RuleRow.grouped(byApplication: rows, order: [AppBlock.key(for: .app(appRef("com.s")))])
        #expect(grouped.map(\.rule.name) == ["s", "x", "a"])
    }

    @Test func rulesSetApartFormTheirOwnBlockThatCanBePlaced() {
        let rows = [row(.app(appRef("com.a")), name: "Apple", rule: "apple"), row(.app(appRef("com.a")), name: "Apple", rule: "apple.com"),
                    row(.app(appRef("com.a")), name: "Apple", rule: "icloud"), row(.app(appRef("com.m")), name: "mDNSResponder", rule: "dns")]
        let split = [rows[2].id: "split:icloud"]
        let grouped = RuleRow.grouped(byApplication: rows, order: [AppBlock.key(for: .app(appRef("com.a"))), AppBlock.key(for: .app(appRef("com.m"))), "split:icloud"], split: split)
        #expect(grouped.map(\.rule.name) == ["apple", "apple.com", "dns", "icloud"])
    }

    @Test func aBlockIsDraggedWithAllItsRules() {
        let ids = [UUID(), UUID()]
        #expect(RuleDrag.ids(from: [RuleDrag.payload(ids)]) == ids && RuleDrag.isBlock([RuleDrag.payload(ids)]))
        #expect(!RuleDrag.isBlock([RuleDrag.payload(ids[0])]))
    }

    @Test func aCollapsedBlockIsOneRowThatIsNotOneOfItsRules() {
        let rows = [row(.app(appRef("com.a")), name: "Alpha", rule: "a1"), row(.app(appRef("com.a")), name: "Alpha", rule: "a2")]
        let key = AppBlock.key(for: .app(appRef("com.a")))
        let grouped = RuleRow.grouped(byApplication: rows, collapsed: [key])
        #expect(grouped.count == 1 && grouped[0].isCollapsed && grouped[0].group?.hidden == 2)
        #expect(!rows.map(\.id).contains(grouped[0].id))
        #expect(grouped[0].id == RuleRow.grouped(byApplication: rows, collapsed: [key])[0].id)
    }

    @Test func rulesByPathAndBySignatureForOneAppShareItsBlock() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("egron-blocks-\(UUID().uuidString)")
        let appURL = dir.appendingPathComponent("Temp.app")
        for folder in ["Contents/MacOS", "Contents/Resources"] {
            try FileManager.default.createDirectory(at: appURL.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: dir) }
        let plist: [String: Any] = ["CFBundleIdentifier": "io.egron.test.blocks", "CFBundleExecutable": "Temp"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: appURL.appendingPathComponent("Contents/Info.plist"))
        for file in ["Contents/MacOS/Temp", "Contents/MacOS/helper", "Contents/Resources/tool"] {
            try Data().write(to: appURL.appendingPathComponent(file))
        }
        func byPath(_ file: String) -> AppMatcher {
            .app(AppRef(name: "Temp", path: appURL.appendingPathComponent(file).path, identifyBy: .path))
        }
        let key = AppBlock.key(for: .app(appRef("io.egron.test.blocks")))
        #expect(AppBlock.key(for: byPath("Contents/MacOS/Temp")) == key)
        #expect(AppBlock.via(for: byPath("Contents/MacOS/Temp")) == nil)
        #expect(AppBlock.key(for: byPath("Contents/MacOS/helper")) == key)
        #expect(AppBlock.via(for: byPath("Contents/MacOS/helper")) == "helper")
        #expect(AppBlock.key(for: byPath("Contents/Resources/tool")) != key)
    }

    @Test func blocklistPseudoRowsStayOnTopAndAreNeverGrouped() {
        let blocklist = Blocklist(id: UUID(), name: "test list", source: .imported(path: "/tmp/x"))
        var pseudo = row(.any, name: "Any app", rule: "list")
        pseudo.blocklist = blocklist
        let grouped = RuleRow.grouped(byApplication: [row(.app(appRef("com.a")), name: "A"), pseudo])
        #expect(grouped.first?.isBlocklist == true && grouped.first?.group == nil)
    }

    @Test func blockKeysFollowBundleIDThenPathThenName() {
        #expect(AppBlock.key(for: .any) == "any")
        #expect(AppBlock.key(for: .appleServices) == "apple-services")
        let groupID = UUID()
        #expect(AppBlock.key(for: .group(groupID)) == "group:\(groupID.uuidString)")
        #expect(AppBlock.key(for: .app(AppRef(name: "X", bundleID: "com.x", path: "/X", identifyBy: .signature))) == "app:com.x")
        #expect(AppBlock.key(for: .app(AppRef(name: "tool", path: "/usr/local/bin/tool", identifyBy: .path))) == "path:/usr/local/bin/tool")
        #expect(AppBlock.key(for: .app(AppRef(name: "mystery"))) == "name:mystery")
    }

    @Test func displayNameFallsBackToTheStoredNameForUnknownApps() {
        // Nothing is installed under this identifier; the stored name (the rule file import's
        // bundle id) is the last resort and must come back unchanged.
        let ref = AppRef(name: "com.egron.definitely-not-installed-xyz",
                         bundleID: "com.egron.definitely-not-installed-xyz", identifyBy: .signature)
        #expect(AppDisplayName.resolve(ref) == "com.egron.definitely-not-installed-xyz")
    }

    @Test func displayNameResolvesTheBundleOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("egron-display-name-\(UUID().uuidString)", isDirectory: true)
        let appURL = dir.appendingPathComponent("TempApp.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL.appendingPathComponent("Contents/MacOS", isDirectory: true),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plist: [String: Any] = ["CFBundleName": "TempAppName", "CFBundleIdentifier": "io.egron.test.tempapp"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: appURL.appendingPathComponent("Contents/Info.plist"))
        try Data().write(to: appURL.appendingPathComponent("Contents/MacOS/TempApp"))

        // Rule files store paths without a leading slash; the resolver must cope.
        let relative = String(appURL.appendingPathComponent("Contents/MacOS/TempApp").path.dropFirst())
        let ref = AppRef(name: "TempApp", path: relative, identifyBy: .path)
        #expect(AppDisplayName.resolve(ref) == "TempAppName")
    }
}

/// The monitor's application focus (the binoculars jump from the rules list).
@MainActor
@Suite("Monitor application focus") struct MonitorFocusTests {

    @Test func focusMatchesTheSameAppByIdentity() {
        let app = AppIdentity(name: "Example", bundleID: "com.example.app",
                              path: "/Applications/Example.app/Contents/MacOS/Example",
                              signing: .developer("Example", team: "T123"))
        #expect(MonitorViewModel.matchesFocus(AppRef(name: "com.example.app", bundleID: "com.example.app",
                                                      identifyBy: .signature), app))
    }

    @Test func focusMatchesByPathWhenThereIsNoBundleID() {
        let app = AppIdentity(name: "tool", path: "/usr/local/bin/tool", signing: .adHoc)
        #expect(MonitorViewModel.matchesFocus(AppRef(name: "tool", path: "/usr/local/bin/tool",
                                                      identifyBy: .path), app))
        #expect(!MonitorViewModel.matchesFocus(AppRef(name: "other", path: "/usr/local/bin/other",
                                                       identifyBy: .path), app))
    }

    @Test func focusFallsBackToTheName() {
        let app = AppIdentity(name: "mystery", path: "/tmp/mystery", signing: .adHoc)
        #expect(MonitorViewModel.matchesFocus(AppRef(name: "mystery"), app))
        #expect(!MonitorViewModel.matchesFocus(AppRef(name: "other"), app))
    }
}