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
    /// The signing identifier ("com.apple.PasswordBreachAgent"), when the code is signed.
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
        case .developerID: String(localized: "Developer ID: \(signerName ?? String(localized: "unknown developer")), verified")
        case .appleSystem: String(localized: "Apple system software, verified")
        case .adHoc: String(localized: "Ad-hoc signature (unsigned developer tool)")
        case .unsigned: String(localized: "Not signed")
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

    public init(name: String, letter: String? = nil, tileHex: String = "#8E8E93", bundleID: String? = nil, path: String,
                helperName: String? = nil, helperBundleID: String? = nil, signing: CodeSigning,
                groupNames: [String] = [], id: String? = nil) {
        self.id = id ?? bundleID ?? path
        self.name = name
        self.letter = letter ?? name.first?.uppercased() ?? "?"
        self.tileHex = tileHex
        self.bundleID = bundleID
        self.path = path
        self.helperName = helperName
        self.helperBundleID = helperBundleID
        self.signing = signing
        self.groupNames = groupNames
    }

    /// A reference to this app. By path, it is pinned to the code that ran (`AppRef.pinnedHash`), or for Apple system
    /// software to its Apple signing identifier (`AppRef.appleSigningID`), which survives macOS and Safari updates.
    public func ref(by identify: IdentifyBy = .signature) -> AppRef {
        let by = bundleID == nil || signing.kind == .adHoc || signing.kind == .unsigned ? IdentifyBy.path : identify
        var ref = AppRef(name: name, letter: letter, tileHex: tileHex, bundleID: bundleID, teamID: signing.teamID, path: path,
                         identifyBy: by)
        if by == .path { ref.pin(to: signing) }
        return ref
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
    /// Identified by path only: the program must be Apple system software with this signing identifier, whatever its
    /// build. Set instead of `pinnedHash` for Apple-signed programs, whose code changes with every macOS update.
    public var appleSigningID: String?

    public init(name: String, letter: String? = nil, tileHex: String = "#8E8E93", bundleID: String? = nil, teamID: String? = nil,
                path: String? = nil, identifyBy: IdentifyBy = .signature, pinnedHash: String? = nil, appleSigningID: String? = nil) {
        self.name = name
        self.letter = letter ?? name.first?.uppercased() ?? "?"
        self.tileHex = tileHex; self.bundleID = bundleID; self.teamID = teamID; self.path = path; self.identifyBy = identifyBy
        self.pinnedHash = pinnedHash; self.appleSigningID = appleSigningID
    }

    /// Ties a path reference to the program `signing` describes: Apple system software by its signing identifier,
    /// anything else by its code directory hash.
    public mutating func pin(to signing: CodeSigning) {
        if signing.kind == .appleSystem, let id = signing.identifier, !id.isEmpty {
            appleSigningID = id; pinnedHash = nil
        } else {
            pinnedHash = signing.cdhash; appleSigningID = nil
        }
    }

    /// No pin: matches whatever program is at the path.
    public var isUnpinned: Bool { pinnedHash == nil && appleSigningID == nil }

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
            if let appleSigningID { return app.signing.kind == .appleSystem && app.signing.identifier == appleSigningID }
            guard let pinnedHash else { return true }
            return app.signing.cdhash == pinnedHash
        }
    }

    /// Identified by path and pinned, but the program now at that path is different code.
    public func isChangedProgram(_ app: AppIdentity) -> Bool {
        guard identifyBy == .path, let path, path == app.path, appleSigningID == nil, let pinnedHash else { return false }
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
