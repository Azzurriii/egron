import SwiftUI
import AppKit
import EgronCore

// MARK: - Display helpers

extension Blocklist {
    /// "Local file" (also the sort key of the Source column).
    var sourceTitle: String {
        switch source { case .imported: "Local file" }
    }
    var sourceSymbol: String {
        switch source { case .imported: "doc.text" }
    }
    var statusTitle: String { status.title }
    var statusTone: TagLabel.Tone {
        switch status { case .on: .success; case .off: .neutral }
    }
    /// The file behind an imported list.
    var importedFileURL: URL? {
        if case .imported(let path) = source { URL(fileURLWithPath: path) } else { nil }
    }
    /// When the entries were last read from the file.
    var updatedText: String { Formatting.shortDate(updatedAt) }
}

/// `containedKinds` walks every entry; lists can be large, so the result is remembered per list.
enum BlocklistKindsCache {
    private static var store: [UUID: (entries: Int, updatedAt: Date, text: String)] = [:]

    static func kinds(for list: Blocklist) -> String {
        if list.entries.isEmpty { return "Empty" }
        if let hit = store[list.id], hit.entries == list.entries.count, hit.updatedAt == list.updatedAt { return hit.text }
        let text = list.containedKinds
        store[list.id] = (list.entries.count, list.updatedAt, text)
        return text
    }
}

// MARK: - Model glue

extension AppModel {
    /// Toggle binding for a list's global on/off switch.
    func blocklistEnabledBinding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { self.blocklists.first { $0.id == id }?.isEnabled ?? false },
                set: { newValue in
                    if let l = self.blocklists.first(where: { $0.id == id }), l.isEnabled != newValue { self.toggleBlocklist(id) }
                })
    }

    /// Opens the rule editor with an allow rule for `query` that is marked as an exception to `list`.
    /// The rule is only stored when the user saves the editor.
    func presentBlocklistException(for list: Blocklist, query: String) {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard let group = defaultGroup else {
            lastError = ModelError(title: "No rule group", message: "Create a rule group first, then add the exception.")
            return
        }
        let server: ServerMatcher
        if let cidr = CIDR(q) { server = .cidr(cidr) }
        else if DomainName.isValid(q) { server = .host(DomainName.normalize(q)) }
        else {
            lastError = ModelError(title: "Can’t add an exception", message: "“\(query)” is not a valid domain or address.")
            return
        }
        let rule = Rule(action: .allow, condition: RuleCondition(server: server), groupID: group.id, exceptionForBlocklistID: list.id)
        ruleEditorRequest = RuleEditorRequest(rule: rule, isNew: true, context: "Exception to the blocklist “\(list.name)”")
    }
}

// MARK: - File panels

@MainActor enum BlocklistFiles {
    /// Lets the user pick one or more local text files. Nothing is read here.
    static func chooseFiles() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "Import Blocklist"
        panel.message = "Choose text files with one domain, address or range per line. Egron reads them as data only."
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// Asks where to save, then writes the list's entries, one per line, through the model.
    static func exportEntries(of list: Blocklist, model: AppModel) {
        let panel = NSSavePanel()
        panel.title = "Export Entries"
        panel.nameFieldStringValue = (list.name as NSString).deletingPathExtension + ".txt"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try model.exportBlocklist(list.id, to: url) }
        catch { model.lastError = ModelError(title: "Couldn’t export “\(list.name)”", message: error.localizedDescription) }
    }

    static func reveal(_ list: Blocklist, model: AppModel) {
        guard let url = list.importedFileURL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            model.lastError = ModelError(title: "File not found", message: "“\(url.path)” has been moved or deleted. The list keeps working from the entries Egron already imported.")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
