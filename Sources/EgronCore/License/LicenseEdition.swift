import Foundation
import Security

/// Which features need a license in the running copy of Egron.
///
/// Egron is open source (AGPL). Copies signed by Egron's own Developer ID team ask for an Egron Pro license for the
/// Pro features; a copy built from source and signed by anyone else (or not signed at all) has every feature
/// unlocked.
public enum LicenseEdition {
    /// The Developer ID team that signs official Egron releases.
    public static let officialTeamID = "2X8CQ6FBH2"

    /// True when this process is signed by `officialTeamID`.
    public static func isOfficialBuild() -> Bool {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return false }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String == officialTeamID
    }
}
