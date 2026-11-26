import AppKit
import UniformTypeIdentifiers
import EgronCore

/// An application the rule editor can target.
nonisolated struct AppCandidate: Identifiable, Hashable, Sendable {
    enum Source: Int, Sendable { case seen, running, installed, chosen }
    var name: String
    var bundleID: String?
    /// The executable's path (what Egron compares with a connection's process), not the `.app` folder.
    var path: String?
    var source: Source
    var teamID: String?
    var tileHex: String
    /// Ad-hoc signed and unsigned tools default to path matching; everything else to code signature.
    var defaultIdentifyBy: IdentifyBy

    var id: String { bundleID ?? path ?? name }

    /// Signature identification needs a bundle identifier; tools without one are identified by path.
    ///
    /// An app picked from the running or installed list is known by its Info.plist only. Its code signature is read
    /// here, when it is chosen, so the rule is pinned to the team that signed it (a bundle identifier alone could be
    /// claimed by another developer's app); one whose signature does not validate is identified by path.
    func ref(identifyBy: IdentifyBy? = nil) -> AppRef {
        var team = teamID
        var by = bundleID == nil ? IdentifyBy.path : (identifyBy ?? defaultIdentifyBy)
        if source != .seen, bundleID != nil, let path {
            let signing = AppCatalog.resolver.identity(executablePath: path).signing
            if signing.isVerified { team = team ?? signing.teamID } else { by = .path }
        }
        return AppRef(name: name, tileHex: tileHex, bundleID: bundleID, teamID: team, path: path, identifyBy: by)
    }

    init(name: String, bundleID: String?, path: String?, source: Source, teamID: String? = nil,
         tileHex: String = "#8E8E93", defaultIdentifyBy: IdentifyBy = .signature) {
        self.name = name; self.bundleID = bundleID; self.path = path; self.source = source
        self.teamID = teamID; self.tileHex = tileHex; self.defaultIdentifyBy = defaultIdentifyBy
    }

    init(identity app: AppIdentity) {
        let ref = app.ref()
        self.init(name: app.name, bundleID: app.bundleID, path: app.path, source: .seen, teamID: ref.teamID,
                  tileHex: app.tileHex, defaultIdentifyBy: ref.identifyBy)
    }

    init(ref: AppRef, source: Source = .chosen) {
        self.init(name: ref.name, bundleID: ref.bundleID, path: ref.path, source: source, teamID: ref.teamID,
                  tileHex: ref.tileHex, defaultIdentifyBy: ref.identifyBy)
    }
}

enum AppCatalog {
    /// Reads code signatures of picked applications (cached per executable).
    nonisolated static let resolver = AppIdentityResolver()

    /// Apps with a Dock presence that are running right now.
    static func running() -> [AppCandidate] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { app in
                guard let name = app.localizedName else { return nil }
                return AppCandidate(name: name, bundleID: app.bundleIdentifier, path: app.executableURL?.path, source: .running)
            }
    }

    /// Application bundles in the standard folders. Reads Info.plists only; runs off the main actor.
    nonisolated static func installed() -> [AppCandidate] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", home + "/Applications"]
        var out: [AppCandidate] = []
        var seen = Set<String>()
        for folder in folders {
            guard let items = try? fm.contentsOfDirectory(atPath: folder) else { continue }
            for item in items where item.hasSuffix(".app") {
                guard let c = candidate(forBundleAt: URL(fileURLWithPath: folder).appendingPathComponent(item), source: .installed), seen.insert(c.id).inserted else { continue }
                out.append(c)
            }
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// An `.app` bundle or a plain executable file.
    nonisolated static func candidate(forFileAt url: URL, source: AppCandidate.Source = .chosen) -> AppCandidate? {
        if url.pathExtension == "app" { return candidate(forBundleAt: url, source: source) }
        guard FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return AppCandidate(name: url.lastPathComponent, bundleID: nil, path: url.path, source: source)
    }

    nonisolated static func candidate(forBundleAt url: URL, source: AppCandidate.Source) -> AppCandidate? {
        guard let bundle = Bundle(url: url) else { return nil }
        let info = bundle.infoDictionary ?? [:]
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? url.deletingPathExtension().lastPathComponent
        return AppCandidate(name: name, bundleID: bundle.bundleIdentifier, path: bundle.executableURL?.path, source: source)
    }

    /// Shows the open panel for an application or a command-line tool.
    static func chooseFile() -> AppCandidate? {
        let panel = NSOpenPanel()
        panel.title = "Choose an Application"
        panel.message = "Choose an application or a command-line tool."
        panel.prompt = "Choose"
        panel.allowedContentTypes = [.application, .unixExecutable]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return candidate(forFileAt: url)
    }
}
