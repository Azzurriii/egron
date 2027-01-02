import SwiftUI
import AppKit
import EgronCore

extension Blocklist {
    /// String(localized: "Local file"), String(localized: "Built in") or String(localized: "Subscription") (also the sort key of the Source column).
    var sourceTitle: String {
        switch source { case .ruleGroup: String(localized: "Rule group"); case .imported: String(localized: "Local file"); case .builtIn: String(localized: "Built in"); case .remote: String(localized: "Subscription") }
    }
    var sourceSymbol: String {
        switch source { case .ruleGroup: "folder"; case .imported: "doc.text"; case .builtIn: "shield.checkered"; case .remote: "link" }
    }
    /// A subscribed list whose last download failed still blocks with its last good entries.
    var statusTitle: String {
        if status == .reportOnly { return String(localized: "Report Only") }
        if lastError != nil && isEnabled { return String(localized: "Update failed") }
        return isEnabled ? String(localized: "On") : String(localized: "Off")
    }
    var statusTone: TagLabel.Tone {
        if lastError != nil && isEnabled { return .warning }
        switch status { case .on: return .success; case .off, .reportOnly: return .neutral }
    }
    var importedFileURL: URL? {
        if case .imported(let path) = source { URL(fileURLWithPath: path) } else { nil }
    }
    var updatedText: String { TimeText.shortDate(updatedAt) }
}

/// `localizedKinds` walks every entry; lists can be large, so the result is remembered per list.
enum BlocklistKindsCache {
    private static var store: [UUID: (entries: Int, updatedAt: Date, text: String)] = [:]

    static func kinds(for list: Blocklist) -> String {
        if list.entries.isEmpty { return String(localized: "Empty") }
        if let hit = store[list.id], hit.entries == list.entries.count, hit.updatedAt == list.updatedAt { return hit.text }
        let text = list.localizedKinds
        store[list.id] = (list.entries.count, list.updatedAt, text)
        return text
    }
}

extension AppModel {
    func blocklistEnabledBinding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { self.blocklists.first { $0.id == id }?.isEnabled ?? false },
                set: { newValue in
                    if let l = self.blocklists.first(where: { $0.id == id }), l.isEnabled != newValue { self.toggleBlocklist(id) }
                })
    }

    /// Opens the rule editor with an allow rule for `query`, marked as an exception to `list`. Stored only on Save.
    func presentBlocklistException(for list: Blocklist, query: String) {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard let group = defaultGroup else {
            lastError = ModelError(title: String(localized: "No rule group"), message: String(localized: "Create a rule group first, then add the exception."))
            return
        }
        let server: ServerMatcher
        if let cidr = CIDR(q) { server = .cidr(cidr) }
        else if DomainName.isValid(q) { server = .host(DomainName.normalize(q)) }
        else {
            lastError = ModelError(title: String(localized: "Can’t add an exception"), message: String(localized: "“\(query)” is not a valid domain or address."))
            return
        }
        let rule = Rule(action: .allow, condition: RuleCondition(server: server), groupID: group.id, exceptionForBlocklistID: list.id)
        openRuleEditor(RuleEditorRequest(rule: rule, isNew: true, context: String(localized: "Exception to the blocklist “\(list.name)”")))
    }
}

extension AppModel {
    /// "Update Now": a failure is also shown as an alert.
    func refreshBlocklistReportingErrors(_ id: UUID) {
        Task {
            var declined = false
            await refreshBlocklist(id) { list, count in
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = String(localized: "Update “\(list.name)”?")
                alert.informativeText = String(localized: "The download may be incomplete. Entries would drop from \(Formatting.count(list.entryCount)) to \(Formatting.count(count)).")
                alert.addButton(withTitle: String(localized: "Cancel"))
                alert.addButton(withTitle: String(localized: "Update Now")).hasDestructiveAction = true
                declined = alert.runModal() != .alertSecondButtonReturn
                return !declined
            }
            guard !declined else { return }
            if let list = blocklists.first(where: { $0.id == id }), let error = list.lastError {
                fail(String(localized: "Couldn’t update “\(list.name)”"), error)
            }
        }
    }
}

@MainActor enum BlocklistFiles {
    static func chooseFiles() -> (urls: [URL], reportOnly: Bool) {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Import Blocklist")
        panel.message = String(localized: "Choose text files with one domain, address or range per line. Egron reads them as data only.")
        panel.prompt = String(localized: "Import")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        let report = NSButton(checkboxWithTitle: String(localized: "Report only for new lists"), target: nil, action: nil)
        report.sizeToFit()
        panel.accessoryView = report
        panel.isAccessoryViewDisclosed = true
        let accepted = panel.runModal() == .OK
        return (accepted ? panel.urls : [], report.state == .on)
    }

    static func exportEntries(of list: Blocklist, model: AppModel) {
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Entries")
        panel.nameFieldStringValue = (list.name as NSString).deletingPathExtension + ".txt"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try model.exportBlocklist(list.id, to: url) }
        catch { model.lastError = ModelError(title: String(localized: "Couldn’t export “\(list.name)”"), message: error.localizedText) }
    }

    static func reveal(_ list: Blocklist, model: AppModel) {
        guard let url = list.importedFileURL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            model.lastError = ModelError(title: String(localized: "File not found"), message: String(localized: "“\(url.path)” has been moved or deleted. The list keeps working from the entries Egron already imported."))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
