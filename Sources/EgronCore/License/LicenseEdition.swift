import Foundation
import Security

/// Official Egron builds (signed by Egron's Developer ID team) require an Egron Pro license for Pro features; builds from source have every feature unlocked.
public enum LicenseEdition {
    /// The Developer ID team that signs official Egron releases.
    public static let officialTeamID = "2X8CQ6FBH2"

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
