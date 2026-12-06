import Foundation
import Darwin
import Security

/// libsystem_kernel; not in the SDK's Swift overlay. Reads code signing state the kernel holds for a process.
@_silgen_name("csops")
private func csops(_ pid: pid_t, _ ops: UInt32, _ buffer: UnsafeMutableRawPointer?, _ size: Int) -> Int32
@_silgen_name("csops_audittoken")
private func csops_audittoken(_ pid: pid_t, _ ops: UInt32, _ buffer: UnsafeMutableRawPointer?, _ size: Int,
                              _ token: UnsafeMutablePointer<audit_token_t>?) -> Int32

/// Resolves a process to an `AppIdentity`.
///
/// Signature checks cover the executable and its certificate chain, not every bundled resource (slow for large apps).
/// - A connection's process is checked as the running code its audit token names (`identity(auditToken:)`), so a file
///   swapped on disk after launch, or a process that lost its valid signature, is never taken for the app it replaced.
///   Results are kept per process instance (pid and pid version), which a reused pid never shares.
/// - Lookups by path or pid check the file on disk and are kept only while that file is unchanged (device, inode,
///   size, modification time), so an updated or replaced app is checked again.
public final class AppIdentityResolver: @unchecked Sendable {
    private struct ProcessKey: Hashable { var pid: Int32; var version: Int32 }
    private struct FileStamp: Equatable { var device: Int32; var inode: UInt64; var size: Int64; var modified: Int; var modifiedNanos: Int }

    private let lock = NSLock()
    private var byPath: [String: (stamp: FileStamp, identity: AppIdentity)] = [:]
    private var byProcess: [ProcessKey: AppIdentity] = [:]
    private let capacity: Int

    public init(capacity: Int) {
        self.capacity = max(16, capacity)
    }

    public convenience init() { self.init(capacity: 4096) }

    public static func executablePath(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    public static func isRunning(pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// `fallbackName` is used, and the identity marked unsigned, when the executable path cannot be read.
    public func identity(pid: Int32, fallbackName: String) -> AppIdentity {
        guard let path = Self.executablePath(pid: pid) else { return Self.unreadable(fallbackName) }
        return identity(executablePath: path)
    }

    public func identity(executablePath path: String) -> AppIdentity {
        let stamp = Self.stamp(path)
        if let stamp, let hit = lock.withLock({ byPath[path] }), hit.stamp == stamp { return hit.identity }
        let url = URL(fileURLWithPath: path)
        // A bundled tool has a signature of its own; the bundle's would give it the application's identifier.
        let signed = Self.isBundledTool(url) ? url : Self.innerBundle(of: url) ?? url
        let identity = Self.describe(path: path, signing: Self.codeSigning(for: signed, fallback: url))
        if let stamp {
            lock.withLock {
                if byPath.count >= capacity { byPath.removeAll(keepingCapacity: true) }
                byPath[path] = (stamp, identity)
            }
        }
        return identity
    }

    /// The identity of the code running in the process an audit token names. `fallbackName` is used, and the
    /// identity marked unsigned, when the process is gone or its code cannot be read.
    public func identity(auditToken token: audit_token_t, fallbackName: String) -> AppIdentity {
        let key = ProcessKey(pid: audit_token_to_pid(token), version: audit_token_to_pidversion(token))
        if let hit = lock.withLock({ byProcess[key] }) { return hit }
        var tokenCopy = token
        let tokenData = withUnsafeBytes(of: &tokenCopy) { Data($0) }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: tokenData] as CFDictionary, [], &code) == errSecSuccess,
              let code else {
            guard var identity = Self.executablePath(pid: key.pid).map({ identity(executablePath: $0) }) else { return Self.unreadable(fallbackName) }
            identity.signing.cdhash = Self.runningCodeHash(token)
            return identity
        }
        // The kernel's path of the running executable (the code object's own path is its bundle folder).
        guard let path = Self.executablePath(pid: key.pid) else { return Self.unreadable(fallbackName) }
        var signing = Self.codeSigning(running: code)
        // What runs, from the kernel, not the file now at the path.
        signing.cdhash = Self.runningCodeHash(token)
        let identity = Self.describe(path: path, signing: signing)
        lock.withLock {
            if byProcess.count >= capacity {
                byProcess = byProcess.filter { Self.isRunning(pid: $0.key.pid) }
                if byProcess.count >= capacity { byProcess.removeAll(keepingCapacity: true) }
            }
            byProcess[key] = identity
        }
        return identity
    }

    /// The identity of a running process by pid, checked as running code like `identity(auditToken:)`. Not cached:
    /// a pid alone can be reused, so this is for inspection, not for the flow path.
    func runningIdentity(pid: Int32) -> AppIdentity? {
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess,
              let code, let path = Self.executablePath(pid: pid) else { return nil }
        var signing = Self.codeSigning(running: code)
        signing.cdhash = Self.runningCodeHash(pid: pid)
        return Self.describe(path: path, signing: signing)
    }

    private static let csOpsCDHash: UInt32 = 5 // CS_OPS_CDHASH
    private static let cdhashLength = 20

    /// The code directory hash the kernel holds for the process an audit token names, or `nil` when it has none
    /// (unsigned code) or the process is gone. A reused pid fails the token's version check.
    public static func runningCodeHash(_ token: audit_token_t) -> String? {
        var token = token
        var buffer = [UInt8](repeating: 0, count: cdhashLength)
        let result = buffer.withUnsafeMutableBytes { csops_audittoken(audit_token_to_pid(token), csOpsCDHash, $0.baseAddress, cdhashLength, &token) }
        return result == 0 ? hex(buffer) : nil
    }

    static func runningCodeHash(pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: cdhashLength)
        let result = buffer.withUnsafeMutableBytes { csops(pid, csOpsCDHash, $0.baseAddress, cdhashLength) }
        return result == 0 ? hex(buffer) : nil
    }

    /// The code directory hash of the file at `path` for this Mac's architecture, or `nil` when it is not signed.
    public static func codeHash(executablePath path: String) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return (dict[kSecCodeInfoUnique as String] as? Data).map { hex([UInt8]($0)) }
    }

    private static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    private static func unreadable(_ name: String) -> AppIdentity {
        AppIdentity(name: name, tileHex: tileHex(for: name), path: "", signing: CodeSigning(kind: .unsigned), id: "process:\(name)")
    }

    private static func stamp(_ path: String) -> FileStamp? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return FileStamp(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                         modified: info.st_mtimespec.tv_sec, modifiedNanos: info.st_mtimespec.tv_nsec)
    }

    private static let bundleExtensions: Set<String> = ["app", "xpc", "appex", "framework", "systemextension", "bundle", "plugin"]

    /// The innermost bundle (not a framework) holding the executable.
    private static func innerBundle(of url: URL) -> URL? {
        var inner: URL?
        var current = URL(fileURLWithPath: "/")
        for component in url.pathComponents.dropFirst() {
            current.appendPathComponent(component)
            let ext = (component as NSString).pathExtension.lowercased()
            if bundleExtensions.contains(ext), ext != "framework" { inner = current }
        }
        return inner
    }

    /// Names the executable at `path`: the outermost `.app` is "the application", the innermost bundle holding the
    /// executable is the helper.
    private static func describe(path: String, signing: CodeSigning) -> AppIdentity {
        let url = URL(fileURLWithPath: path)
        let outerApp = outerApp(of: url)
        let innerBundle = innerBundle(of: url)
        let executableName = url.lastPathComponent

        guard let appURL = outerApp, let bundle = Bundle(url: appURL) else {
            let standalone = innerBundle.flatMap(Bundle.init(url:))
            let name = standalone.flatMap(displayName) ?? executableName
            let bundleID = standalone?.bundleIdentifier
            return AppIdentity(name: name, tileHex: tileHex(for: bundleID ?? path), bundleID: bundleID, path: path, signing: signing)
        }
        if isBundledTool(url, in: appURL, innerBundle: innerBundle) {
            let identifier = signing.isVerified ? signing.identifier : nil
            return AppIdentity(name: executableName, tileHex: tileHex(for: identifier ?? path), bundleID: identifier, path: path,
                               signing: signing, containerBundleID: bundle.bundleIdentifier)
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

    /// Folders of an application bundle that hold programs of their own (toolchains, command line tools) rather
    /// than parts of the application.
    private static let toolFolders: Set<String> = ["Developer", "Resources"]

    static func isBundledTool(_ url: URL, in appURL: URL, innerBundle: URL?) -> Bool {
        let inside = url.pathComponents.dropFirst(appURL.pathComponents.count)
        guard inside.first == "Contents", let folder = inside.dropFirst().first, toolFolders.contains(folder) else { return false }
        return innerBundle?.pathComponents == appURL.pathComponents
    }

    /// The application the program at `path` is part of, and whether it is that application's main program.
    /// Nil outside an application and for a bundled tool, which is a program of its own.
    public static func owningApplication(executablePath path: String) -> (bundleID: String, isMain: Bool)? {
        let url = URL(fileURLWithPath: path)
        guard !isBundledTool(url), let app = outerApp(of: url), let bundle = Bundle(url: app),
              let bundleID = bundle.bundleIdentifier else { return nil }
        return (bundleID, url.path == app.appendingPathComponent("Contents/MacOS/\(bundle.executableURL?.lastPathComponent ?? "")").path)
    }

    private static func isBundledTool(_ url: URL) -> Bool {
        guard let app = outerApp(of: url), let inner = innerBundle(of: url) else { return false }
        return isBundledTool(url, in: app, innerBundle: inner)
    }

    private static func outerApp(of url: URL) -> URL? {
        var current = URL(fileURLWithPath: "/")
        for component in url.pathComponents.dropFirst() {
            current.appendPathComponent(component)
            if (component as NSString).pathExtension.lowercased() == "app" { return current }
        }
        return nil
    }

    private static func displayName(_ bundle: Bundle) -> String? {
        let info = bundle.localizedInfoDictionary ?? [:]
        let plain = bundle.infoDictionary ?? [:]
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let s = (info[key] ?? plain[key]) as? String, !s.isEmpty { return s }
        }
        return nil
    }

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
        let check = SecCSFlags(rawValue: kSecCSDoNotValidateResources)
        return classify(info: code) { SecStaticCodeCheckValidity(code, check, $0) == errSecSuccess }
    }

    /// Checks a running process: the kernel must still consider its code validly signed, and that code must satisfy
    /// the anchor, so the answer is about what runs and not only about the file it was started from.
    static func codeSigning(running code: SecCode) -> CodeSigning {
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return CodeSigning(kind: .unsigned) }
        // No flags: the dynamic check rejects static-only ones such as `kSecCSDoNotValidateResources` with
        // errSecCSInvalidFlags. It costs a few milliseconds per process instance, once (results are cached).
        return classify(info: staticCode) { SecCodeCheckValidity(code, [], $0) == errSecSuccess }
    }

    private static func classify(info code: SecStaticCode, satisfies: (SecRequirement) -> Bool) -> CodeSigning {
        var infoRef: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef) == errSecSuccess,
              let info = infoRef as? [String: Any] else { return CodeSigning(kind: .unsigned) }
        guard info[kSecCodeInfoIdentifier as String] != nil else { return CodeSigning(kind: .unsigned) }

        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
        let cdhash = (info[kSecCodeInfoUnique as String] as? Data).map { hex([UInt8]($0)) }
        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        if flags & 0x0002 != 0 { return CodeSigning(kind: .adHoc, cdhash: cdhash) } // kSecCodeSignatureAdhoc

        if let appleAnchor, satisfies(appleAnchor) {
            return CodeSigning(kind: .appleSystem, signerName: "Apple", teamID: teamID, cdhash: cdhash, identifier: identifier)
        }
        if let appleGenericAnchor, satisfies(appleGenericAnchor) {
            return CodeSigning(kind: .developerID, signerName: signerName(info) ?? teamID, teamID: teamID, cdhash: cdhash,
                               identifier: identifier)
        }
        // Signed, but the signature does not validate against an Apple-issued chain: treat as not verified.
        return CodeSigning(kind: .unsigned, signerName: signerName(info), teamID: teamID, cdhash: cdhash)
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
