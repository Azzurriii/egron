import Foundation
import Darwin
import Security

/// Turns a process (pid or executable path) into an `AppIdentity`: display name, enclosing application bundle,
/// helper, and the code-signing identity read from the executable on disk.
///
/// Results are cached per executable path. Signature checks validate the executable's own signature and its
/// certificate chain (not every bundled resource, which would take seconds for large apps).
public final class AppIdentityResolver: @unchecked Sendable {
    private let lock = NSLock()
    private var byPath: [String: AppIdentity] = [:]

    public init() {}

    /// Executable path of a running process, or `nil` when it is gone or not visible to this user.
    public static func executablePath(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// True while a process with this pid exists (even if owned by another user).
    public static func isRunning(pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Identity of a running process. `fallbackName` (the short process name) is used when the executable path
    /// cannot be read, in which case the identity is keyed by that name and marked unsigned.
    public func identity(pid: Int32, fallbackName: String) -> AppIdentity {
        guard let path = Self.executablePath(pid: pid) else {
            return AppIdentity(name: fallbackName, tileHex: Self.tileHex(for: fallbackName), path: "",
                               signing: CodeSigning(kind: .unsigned), id: "process:\(fallbackName)")
        }
        return identity(executablePath: path)
    }

    public func identity(executablePath path: String) -> AppIdentity {
        lock.lock()
        if let hit = byPath[path] { lock.unlock(); return hit }
        lock.unlock()
        let identity = Self.resolve(path: path)
        lock.lock()
        byPath[path] = identity
        lock.unlock()
        return identity
    }

    // MARK: - Resolution

    private static let bundleExtensions: Set<String> = ["app", "xpc", "appex", "framework", "systemextension", "bundle", "plugin"]

    private static func resolve(path: String) -> AppIdentity {
        let url = URL(fileURLWithPath: path)
        let components = url.pathComponents
        // Outermost .app is "the application"; the innermost bundle holding the executable is the helper.
        var outerApp: URL?
        var innerBundle: URL?
        var current = URL(fileURLWithPath: "/")
        for component in components.dropFirst() {
            current.appendPathComponent(component)
            let ext = (component as NSString).pathExtension.lowercased()
            if ext == "app", outerApp == nil { outerApp = current }
            if bundleExtensions.contains(ext), ext != "framework" { innerBundle = current }
        }
        let executableName = url.lastPathComponent
        let signing = codeSigning(for: innerBundle ?? url, fallback: url)

        guard let appURL = outerApp, let bundle = Bundle(url: appURL) else {
            // A bare executable (command line tool, daemon).
            let standalone = innerBundle.flatMap(Bundle.init(url:))
            let name = standalone.flatMap(displayName) ?? executableName
            let bundleID = standalone?.bundleIdentifier
            return AppIdentity(name: name, tileHex: tileHex(for: bundleID ?? path), bundleID: bundleID, path: path, signing: signing)
        }
        let appName = displayName(bundle) ?? appURL.deletingPathExtension().lastPathComponent
        var helperName: String?
        var helperBundleID: String?
        if let inner = innerBundle, inner != appURL, let helper = Bundle(url: inner) {
            helperName = displayName(helper) ?? inner.deletingPathExtension().lastPathComponent
            helperBundleID = helper.bundleIdentifier
        } else if url.deletingLastPathComponent().lastPathComponent != "MacOS" || executableName != (bundle.executableURL?.lastPathComponent ?? executableName) {
            helperName = executableName
        }
        let bundleID = bundle.bundleIdentifier
        return AppIdentity(name: appName, tileHex: tileHex(for: bundleID ?? appURL.path), bundleID: bundleID, path: path,
                           helperName: helperName, helperBundleID: helperBundleID, signing: signing)
    }

    private static func displayName(_ bundle: Bundle) -> String? {
        let info = bundle.localizedInfoDictionary ?? [:]
        let plain = bundle.infoDictionary ?? [:]
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let s = (info[key] ?? plain[key]) as? String, !s.isEmpty { return s }
        }
        return nil
    }

    // MARK: - Code signing

    nonisolated(unsafe) private static let appleAnchor: SecRequirement? = requirement("anchor apple")
    nonisolated(unsafe) private static let appleGenericAnchor: SecRequirement? = requirement("anchor apple generic")

    private static func requirement(_ text: String) -> SecRequirement? {
        var req: SecRequirement?
        return SecRequirementCreateWithString(text as CFString, [], &req) == errSecSuccess ? req : nil
    }

    static func codeSigning(for primary: URL, fallback: URL) -> CodeSigning {
        var code: SecStaticCode?
        if SecStaticCodeCreateWithPath(primary as CFURL, [], &code) != errSecSuccess || code == nil {
            guard SecStaticCodeCreateWithPath(fallback as CFURL, [], &code) == errSecSuccess else { return CodeSigning(kind: .unsigned) }
        }
        guard let code else { return CodeSigning(kind: .unsigned) }
        var infoRef: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef) == errSecSuccess,
              let info = infoRef as? [String: Any] else { return CodeSigning(kind: .unsigned) }
        guard info[kSecCodeInfoIdentifier as String] != nil else { return CodeSigning(kind: .unsigned) }

        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
        if flags & 0x0002 != 0 { return CodeSigning(kind: .adHoc) } // kSecCodeSignatureAdhoc

        let check = SecCSFlags(rawValue: kSecCSDoNotValidateResources)
        if let appleAnchor, SecStaticCodeCheckValidity(code, check, appleAnchor) == errSecSuccess {
            return CodeSigning(kind: .appleSystem, signerName: "Apple", teamID: teamID)
        }
        if let appleGenericAnchor, SecStaticCodeCheckValidity(code, check, appleGenericAnchor) == errSecSuccess {
            return CodeSigning(kind: .developerID, signerName: signerName(info) ?? teamID, teamID: teamID)
        }
        // Signed, but the signature does not validate against an Apple-issued chain: treat as not verified.
        return CodeSigning(kind: .unsigned, signerName: signerName(info), teamID: teamID)
    }

    /// "Developer ID Application: Slack Technologies, Inc. (BQR82RBBHL)" → "Slack Technologies, Inc."
    private static func signerName(_ info: [String: Any]) -> String? {
        guard let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first else { return nil }
        var cn: CFString?
        guard SecCertificateCopyCommonName(leaf, &cn) == errSecSuccess, var name = cn as String? else { return nil }
        if let colon = name.range(of: ": ") { name = String(name[colon.upperBound...]) }
        if name.hasSuffix(")"), let open = name.range(of: " (", options: .backwards) { name = String(name[..<open.lowerBound]) }
        return name.isEmpty ? nil : name
    }

    // MARK: - Tile colour

    /// A stable colour for the letter tile shown when an app has no icon, derived from its identifier.
    static func tileHex(for key: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        let hue = Double(hash % 360) / 360.0
        let (r, g, b) = hsb(hue, 0.62, 0.72)
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }

    private static func hsb(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
        let i = Int(h * 6), f = h * 6 - Double(i)
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch i % 6 {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }
}
