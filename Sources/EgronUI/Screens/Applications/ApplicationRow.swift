import SwiftUI
import AppKit
import EgronCore

/// One table row of the Applications screen. Plain values only, so the table's sort comparators can read it
/// from any isolation domain.
nonisolated struct ApplicationRow: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var signing: CodeSigning
    /// Sort key for the signing column (verified first).
    var signingRank: Int
    /// Rules that apply to exactly this app (directly or through an application group), from `AppModel.applications()`.
    var ruleCount: Int
    /// Connection attempts that were allowed / denied.
    var allowed: Int
    var denied: Int
    var sent: UInt64
    var received: UInt64
    /// `.distantPast` when the app has no recorded activity.
    var lastActivity: Date
    var hasActivity: Bool
    var isLive: Bool
}

/// The quick filters above the table.
enum ApplicationFilter: String, CaseIterable, Hashable, Identifiable {
    case all, withRules, denied, unsigned
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All"
        case .withRules: "With Rules"
        case .denied: "Denied Activity"
        case .unsigned: "Unsigned"
        }
    }

    func includes(_ row: ApplicationRow) -> Bool {
        switch self {
        case .all: true
        case .withRules: row.ruleCount > 0
        case .denied: row.denied > 0
        case .unsigned: !row.signing.isVerified
        }
    }
}

// MARK: - Signing presentation

extension CodeSigning {
    var shieldSymbol: String {
        switch kind {
        case .developerID: "checkmark.shield.fill"
        case .appleSystem: "lock.shield.fill"
        case .adHoc: "exclamationmark.shield.fill"
        case .unsigned: "xmark.shield.fill"
        }
    }
    var shieldColor: Color {
        switch kind {
        case .developerID: Theme.allowed
        case .appleSystem: Theme.accent
        case .adHoc: Theme.attention
        case .unsigned: Theme.denied
        }
    }
    /// Short label for the table: the developer's name when known.
    var shortLabel: String {
        switch kind {
        case .developerID: signerName ?? "Developer ID"
        case .appleSystem: "Apple"
        case .adHoc: "Ad-hoc"
        case .unsigned: "Unsigned"
        }
    }
    var rank: Int {
        switch kind { case .appleSystem: 0; case .developerID: 1; case .adHoc: 2; case .unsigned: 3 }
    }
}

/// Shield symbol and label for a signing status.
struct SigningLabel: View {
    let signing: CodeSigning
    var body: some View {
        Label {
            Text(signing.shortLabel).lineLimit(1)
        } icon: {
            Image(systemName: signing.shieldSymbol).foregroundStyle(signing.shieldColor)
        }
        .help(signing.summary)
        .accessibilityLabel(signing.summary)
    }
}

// MARK: - Finder

enum FinderReveal {
    /// Shows the file in Finder. Returns false when it no longer exists.
    @discardableResult
    static func reveal(path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        return true
    }
}
