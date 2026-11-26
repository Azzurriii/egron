import Foundation

/// How an executable is code-signed.
public struct CodeSigning: Sendable, Codable, Hashable {
    public enum Kind: String, Sendable, Codable, Hashable { case developerID, appleSystem, adHoc, unsigned }
    public var kind: Kind
    /// Developer / team display name ("Slack Technologies").
    public var signerName: String?
    public var teamID: String?

    public init(kind: Kind, signerName: String? = nil, teamID: String? = nil) {
        self.kind = kind; self.signerName = signerName; self.teamID = teamID
    }

    public static let apple = CodeSigning(kind: .appleSystem)
    public static let adHoc = CodeSigning(kind: .adHoc)
    public static func developer(_ name: String, team: String? = nil) -> CodeSigning {
        CodeSigning(kind: .developerID, signerName: name, teamID: team)
    }

    /// "Developer ID: Slack Technologies, verified"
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
    /// Display name ("Slack", "node", "com.docker.backend").
    public var name: String
    /// One character for the letter tile ("S", "n", "D").
    public var letter: String
    /// Tile colour as `#RRGGBB`.
    public var tileHex: String
    public var bundleID: String?
    /// Path of the executable that connected (may be a helper inside the app bundle).
    public var path: String
    /// "Slack Helper" when the connection came from a helper of the app.
    public var helperName: String?
    public var helperBundleID: String?
    public var signing: CodeSigning
    /// Names of user-defined application groups this app belongs to (informational; matching uses `AppGroup`).
    public var groupNames: [String]

    public init(name: String, letter: String? = nil, tileHex: String = "#8E8E93", bundleID: String? = nil, path: String,
                helperName: String? = nil, helperBundleID: String? = nil, signing: CodeSigning,
                groupNames: [String] = [], id: String? = nil) {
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
    }

    /// Reference used by rules to identify this app.
    public func ref(by identify: IdentifyBy = .signature) -> AppRef {
        AppRef(name: name, letter: letter, tileHex: tileHex, bundleID: bundleID, teamID: signing.teamID, path: path,
               identifyBy: bundleID == nil || signing.kind == .adHoc || signing.kind == .unsigned ? .path : identify)
    }
}

/// How a rule recognises an application.
public enum IdentifyBy: String, Sendable, Codable, Hashable, CaseIterable {
    /// Bundle / code-signing identifier (+ team when known). Survives updates and moves.
    case signature
    /// Exact executable path. For ad-hoc signed or unsigned tools.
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

    public init(name: String, letter: String? = nil, tileHex: String = "#8E8E93", bundleID: String? = nil, teamID: String? = nil,
                path: String? = nil, identifyBy: IdentifyBy = .signature) {
        self.name = name
        self.letter = letter ?? String(name.first.map { Character($0.uppercased()) } ?? "?")
        self.tileHex = tileHex; self.bundleID = bundleID; self.teamID = teamID; self.path = path; self.identifyBy = identifyBy
    }

    public func matches(_ app: AppIdentity) -> Bool {
        switch identifyBy {
        case .signature:
            guard let bundleID, let appBundle = app.bundleID, bundleID == appBundle || bundleID == app.helperBundleID else { return false }
            // A bundle identifier is only a claim: anyone can write one into an Info.plist. It counts when the
            // code signature behind it validates, and, when the rule names a team, is that team's. An unsigned,
            // ad-hoc or differently signed copy of the identifier never matches.
            guard app.signing.isVerified else { return false }
            if let teamID { return teamID == app.signing.teamID }
            return true
        case .path:
            guard let path else { return false }
            return path == app.path
        }
    }

    /// Same application, regardless of how it is identified.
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
