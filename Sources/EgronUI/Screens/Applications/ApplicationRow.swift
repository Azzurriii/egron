import SwiftUI
import AppKit
import EgronCore

/// Plain values only, so table sort comparators can read it from any isolation domain.
nonisolated struct ApplicationRow: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var signing: CodeSigning
    var signingRank: Int
    /// Rules that apply to exactly this app (directly or through an application group), from `AppModel.applications()`.
    var ruleCount: Int
    var allowed: Int
    var denied: Int
    var sent: UInt64
    var received: UInt64
    /// `.distantPast` when the app has no recorded activity.
    var lastActivity: Date
    var hasActivity: Bool
    var isLive: Bool
}

enum ApplicationFilter: String, CaseIterable, Hashable, Identifiable {
    case all, withRules, denied, unsigned
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: String(localized: "All", comment: "A filter: every application.")
        case .withRules: String(localized: "With Rules")
        case .denied: String(localized: "Denied Activity")
        case .unsigned: String(localized: "Unsigned")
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
    var shortLabel: String {
        switch kind {
        case .developerID: signerName ?? "Developer ID"
        case .appleSystem: "Apple"
        case .adHoc: String(localized: "Ad-hoc")
        case .unsigned: String(localized: "Unsigned")
        }
    }
    var rank: Int {
        switch kind { case .appleSystem: 0; case .developerID: 1; case .adHoc: 2; case .unsigned: 3 }
    }
}

struct SigningLabel: View {
    let signing: CodeSigning
    var body: some View {
        Label {
            Text(signing.shortLabel).lineLimit(1)
        } icon: {
            Image(systemName: signing.shieldSymbol).foregroundStyle(signing.shieldColor)
        }
        .help(signing.localizedSummary)
        .accessibilityLabel(signing.localizedSummary)
    }
}

enum FinderReveal {
    /// Shows the file in Finder. Returns false when it no longer exists.
    @discardableResult
    static func reveal(path: String) -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        return true
    }
}
