import Foundation
import SQLite3
import EgronCore

nonisolated extension Error {
    /// The error in the app's language. macOS words its own errors; EgronCore words its errors in English for the
    /// command line tool, so the app has its own text for them.
    var localizedText: String {
        switch self {
        case let error as LicenseError: error.text
        case let error as KeychainLicenseVault.KeychainError: error.text
        case let error as RulesArchive.ImportError: error.text
        case let error as DBIPDatabase.Failure: error.text
        case let error as BlocklistDownload.Failure: error.text
        case let error as SQLiteError: error.text
        default: localizedDescription
        }
    }
}

nonisolated private extension SQLiteError {
    var text: String {
        if code == SQLITE_FULL {
            return String(localized: "Your disk is full. Free up some space, then try again.")
        }
        return String(localized: "SQLite error \(String(code)): \(message)",
                        comment: "A SQLite error code, then the message SQLite gives.")
    }
}

nonisolated private extension LicenseError {
    var text: String {
        switch self {
        case .invalidKey: String(localized: "This license key isn’t valid. Check that you pasted the whole key from your receipt.")
        case .notPermitted(""): String(localized: "This key can’t be activated on this Mac.")
        case .notPermitted(let detail): String(localized: "This key can’t be activated on this Mac: \(detail)")
        case .rejected(""): String(localized: "Polar rejected the license key.")
        case .rejected(let detail): String(localized: "Polar rejected the license key: \(detail)")
        case .unreachable(let detail):
            String(localized: "Couldn’t reach Polar to check the license. \(detail) If a rule in Egron or another firewall blocks api.polar.sh, allow it and try again.")
        case .server(let code): String(localized: "Polar answered with an unexpected error (HTTP \(String(code))). Try again later.")
        }
    }
}

nonisolated private extension KeychainLicenseVault.KeychainError {
    var text: String {
        let detail = SecCopyErrorMessageString(status, nil) as String? ?? String(status)
        return String(localized: "The keychain couldn’t store the license: \(detail)")
    }
}

nonisolated private extension RulesArchive.ImportError {
    var text: String {
        switch self {
        case .tooLarge: String(localized: "The file is too large to be a rules export.")
        case .unsupportedVersion(let v): String(localized: "This rules file uses format version \(String(v)), which this version of Egron does not understand.")
        case .invalid(let detail): String(localized: "The rules file is not valid: \(detail)")
        }
    }
}

nonisolated private extension DBIPDatabase.Failure {
    var text: String {
        switch self {
        case .notPublished: String(localized: "DB-IP has not published a database for this month or last month.")
        case .http(let code): String(localized: "The download server answered with status \(String(code)).")
        case .wrongType(let type, .city): String(localized: "The downloaded file is a \(type) database, not a city database.")
        case .wrongType(let type, .asn): String(localized: "The downloaded file is a \(type) database, not a network database.")
        }
    }
}

nonisolated private extension BlocklistDownload.Failure {
    var text: String {
        switch self {
        case .notHTTPS: String(localized: "Egron only downloads lists over HTTPS.")
        case .http(let code): String(localized: "The server answered with status \(String(code)).")
        case .tooLarge: String(localized: "The list is larger than \(BlocklistParser.maxBytes / 1_048_576) MB.")
        case .tooManyEntries: String(localized: "The list has more than \(BlocklistParser.maxEntries) entries.")
        case .empty(rejectedLines: 0): String(localized: "The download is empty.")
        case .empty(let rejected): String(localized: "The download has no domains, addresses or ranges Egron can read (\(rejected) lines skipped).")
        case .notText: String(localized: "The download is not a text file.")
        }
    }
}
