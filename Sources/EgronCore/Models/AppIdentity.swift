import Foundation

/// How an executable is code-signed.
public struct CodeSigning: Sendable, Codable, Hashable {
    public enum Kind: String, Sendable, Codable, Hashable { case developerID, appleSystem, adHoc, unsigned }
    public var kind: Kind
    public var signerName: String?
    public var teamID: String?
    /// The code directory hash (hex) of the code that ran, when it is signed (ad hoc included). For a connection it
    /// is the kernel's value for the running process; for a file, the value for this Mac's architecture.
    public var cdhash: String?
    /// The code signing identifier, for example "com.apple.git-remote-http".
    public var identifier: String?

    public init(kind: Kind, signerName: String? = nil, teamID: String? = nil, cdhash: String? = nil, identifier: String? = nil) {
        self.kind = kind; self.signerName = signerName; self.teamID = teamID; self.cdhash = cdhash; self.identifier = identifier
    }

    public static let apple = CodeSigning(kind: .appleSystem)
    public static let adHoc = CodeSigning(kind: .adHoc)
    public static func developer(_ name: String, team: String? = nil) -> CodeSigning {
        CodeSigning(kind: .developerID, signerName: name, teamID: team)
    }

    public var summary: String {
        switch kind {
        case .developerID: "Developer ID: \(signerName ?? "unknown developer"), verified"
        case .appleSystem: "Apple system software, verified"
        case .adHoc: "Ad-hoc signature (unsigned developer tool)"
        case .unsigned: "Not signed"
        }
    }
    public var isVerified: Bool { kind == .developerID || kind == .appleSystem }
}

/// The process (application) behind a connection.
public struct AppIdentity: Sendable, Codable, Hashable, Identifiable {
    /// Stable key: the bundle identifier when there is one, otherwise the executable path.
    public var id: String
    public var name: String
    public var letter: String
    public var tileHex: String
    public var bundleID: String?
    public var path: String
    public var helperName: String?
    public var helperBundleID: String?
    public var signing: CodeSigning
    public var groupNames: [String]
    /// For a tool shipped inside an application bundle: that application's identifier. The tool is an application of
    /// its own, so the container's Allow rules do not cover it, while its Deny and Ask rules still do.
    public var containerBundleID: String?

    public init(name: String, letter: String? = nil, tileHex: String = "#8E8E93", bundleID: String? = nil, path: String,
                helperName: String? = nil, helperBundleID: String? = nil, signing: CodeSigning,
                groupNames: [String] = [], containerBundleID: String? = nil, id: String? = nil) {
        self.id = id ?? bundleID ?? path
        self.name = name
        self.letter = letter ?? String(name.first.map { Character($0.uppercased()) } ?? "?")
        self.tileHex = tileHex
        self.bundleID = bundleID
        self.path = path
        self.helperName = helperName
        self.helperBundleID = helperBundleID
        self.signing = signing
        self.groupNames = groupNames
        self.containerBundleID = containerBundleID
    }

    /// A reference to this app. By path, it is pinned to the code that ran (`AppRef.pinnedHash`).
    public func ref(by identify: IdentifyBy = .signature) -> AppRef {
        let by = bundleID == nil || signing.kind == .adHoc || signing.kind == .unsigned ? IdentifyBy.path : identify
        return AppRef(name: name, letter: letter, tileHex: tileHex, bundleID: bundleID, teamID: signing.teamID, path: path,
                      identifyBy: by, pinnedHash: by == .path ? signing.cdhash : nil)
    }
}

/// How a rule recognises an application.
public enum IdentifyBy: String, Sendable, Codable, Hashable, CaseIterable {
    /// Bundle / code-signing identifier (+ team when known). Survives updates and moves.
    case signature
    case path

    public var title: String { self == .signature ? "Code signature" : "Executable path" }
}

/// An application as referenced from a rule (what the rule editor's "App" picker produces).
public struct AppRef: Sendable, Codable, Hashable {
    public var name: String
    public var letter: String
    public var tileHex: String
    public var bundleID: String?
    public var teamID: String?
    public var path: String?
    public var identifyBy: IdentifyBy
    /// Identified by path only: the code directory hash of the program the rule was made for. A program at the same
    /// path with other code (replaced, rebuilt, updated) does not match. `nil` matches whatever is at the path.
    public var pinnedHash: String?

    public init(name: String, letter: String? = nil, tileHex: String = "#8E8E93", bundleID: String? = nil, teamID: String? = nil,
                path: String? = nil, identifyBy: IdentifyBy = .signature, pinnedHash: String? = nil) {
        self.name = name
        self.letter = letter ?? String(name.first.map { Character($0.uppercased()) } ?? "?")
        self.tileHex = tileHex; self.bundleID = bundleID; self.teamID = teamID; self.path = path; self.identifyBy = identifyBy
        self.pinnedHash = pinnedHash
    }

    public func matches(_ app: AppIdentity) -> Bool {
        switch identifyBy {
        case .signature:
            guard let bundleID, let appBundle = app.bundleID, bundleID == appBundle || bundleID == app.helperBundleID else { return false }
            // A bundle identifier is only a claim: anyone can put one in an Info.plist. It matches only when the code
            // signature validates and belongs to the rule's team. Every Developer ID signature names a team, so a rule
            // without one was made for Apple's own software (which has no team identifier) and needs Apple's signature;
            // otherwise any developer could claim "com.apple.Safari" and inherit Safari's rules.
            guard app.signing.isVerified else { return false }
            if let teamID { return teamID == app.signing.teamID }
            return app.signing.kind == .appleSystem
        case .path:
            guard let path, path == app.path else { return false }
            guard let pinnedHash else { return true }
            return app.signing.cdhash == pinnedHash
        }
    }

    /// True when `app` is a tool inside the application this reference names. Used by Deny and Ask rules only.
    public func contains(toolIn app: AppIdentity) -> Bool {
        identifyBy == .signature && bundleID != nil && bundleID == app.containerBundleID
    }

    /// Identified by path and pinned, but the program now at that path is different code.
    public func isChangedProgram(_ app: AppIdentity) -> Bool {
        guard identifyBy == .path, let path, path == app.path, let pinnedHash else { return false }
        return app.signing.cdhash != pinnedHash
    }

    public func isSameApp(as other: AppRef) -> Bool {
        if let a = bundleID, let b = other.bundleID { return a == b }
        if let a = path, let b = other.path { return a == b }
        return name == other.name
    }
}

/// A user-defined set of applications ("Simulator", "Browsers") that rules can target as one.
public struct AppGroup: Sendable, Codable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var members: [AppRef]

    public init(id: UUID = UUID(), name: String, members: [AppRef] = []) {
        self.id = id; self.name = name; self.members = members
    }

    public func contains(_ app: AppIdentity) -> Bool { members.contains { $0.matches(app) } }
}
