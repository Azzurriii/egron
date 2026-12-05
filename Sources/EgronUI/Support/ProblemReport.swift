import Foundation
import AppKit
import OSLog
import EgronCore

/// Where problem reports go. All come from the app's Info.plist (`EGRON_ISSUES_URL`, `EGRON_SUPPORT_EMAIL` and
/// `EGRON_CONTACT_URL` in `App/Egron.xcconfig`); a destination that is not set has no menu item.
public struct ReportDestinations: Sendable, Equatable {
    /// The repository's "new issue" page, for example `https://github.com/owner/repo/issues/new`.
    public var issuesURL: URL?
    public var supportEmail: String?
    /// The website's contact page.
    public var contactURL: URL?

    public init(issuesURL: URL?, supportEmail: String?, contactURL: URL? = nil) {
        self.issuesURL = issuesURL
        self.supportEmail = supportEmail
        self.contactURL = contactURL
    }

    static let issuesURLKey = "EgronIssuesURL"
    static let supportEmailKey = "EgronSupportEmail"
    static let contactURLKey = "EgronContactURL"

    public init(infoDictionary info: [String: Any]?) {
        func value(_ key: String) -> String? {
            let s = (info?[key] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            // An unset build setting leaves the value empty.
            return s.isEmpty || s.hasPrefix("$(") ? nil : s
        }
        func https(_ key: String) -> URL? { value(key).flatMap { URL(string: $0) }.flatMap { $0.scheme == "https" ? $0 : nil } }
        issuesURL = https(Self.issuesURLKey)
        supportEmail = value(Self.supportEmailKey).flatMap { $0.contains("@") ? $0 : nil }
        contactURL = https(Self.contactURLKey)
    }

    public static var main: ReportDestinations { ReportDestinations(infoDictionary: Bundle.main.infoDictionary) }
}

/// The facts a report needs that users rarely know to include. Holds nothing about rules, hosts or history.
public struct ProblemReport: Sendable, Equatable {
    public var appVersion: String
    public var macOSVersion: String
    public var mac: String
    public var filter: String

    public init(appVersion: String, macOSVersion: String, mac: String, filter: String) {
        self.appVersion = appVersion
        self.macOSVersion = macOSVersion
        self.mac = mac
        self.filter = filter
    }

    /// Issue form template in `.github/ISSUE_TEMPLATE`; its field ids match the query items below.
    static let issueTemplate = "bug.yml"
    static let emailSubject = "Egron problem report"

    /// The issue form with the facts filled in. The user writes the rest and submits it themselves.
    public func issueURL(base: URL) -> URL? {
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        parts.queryItems = (parts.queryItems ?? []) + [
            URLQueryItem(name: "template", value: Self.issueTemplate),
            URLQueryItem(name: "version", value: appVersion),
            URLQueryItem(name: "macos", value: macOSVersion),
            URLQueryItem(name: "mac", value: mac),
            URLQueryItem(name: "filter", value: filter),
        ]
        return parts.url
    }

    /// A new message in the user's mail app, addressed and with the facts in the body.
    public func mailURL(to address: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = address
        parts.queryItems = [
            URLQueryItem(name: "subject", value: Self.emailSubject),
            URLQueryItem(name: "body", value: emailBody),
        ]
        // URLComponents leaves "+" alone, which mail apps read as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }

    var facts: String {
        """
        Egron: \(appVersion)
        macOS: \(macOSVersion)
        Mac: \(mac)
        Filter: \(filter)
        """
    }

    var emailBody: String {
        """
        What happened:


        Steps to reproduce:


        \(facts)
        """
    }

    /// The facts and, when given, recent log lines, for the user to paste into a report.
    public func diagnostics(log: [String]) -> String {
        var text = facts
        if !log.isEmpty {
            text += "\n\nLog of the Egron app, last \(Self.logWindowMinutes) minutes (the filter extension's log is not included):\n"
            text += log.joined(separator: "\n")
        }
        return text
    }

    nonisolated static let logWindowMinutes = 30
    nonisolated static let logLineLimit = 300
}

extension ProblemReport {
    /// The report for this Mac and this run of the app.
    public static func current(status: FilterStatus, mode: OperatingMode) -> ProblemReport {
        ProblemReport(
            appVersion: appVersionText(Bundle.main.infoDictionary),
            macOSVersion: macOSVersionText(),
            mac: macText(),
            filter: filterText(status: status, mode: mode)
        )
    }

    static func appVersionText(_ info: [String: Any]?) -> String {
        let version = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        switch (version, build) {
        case let (v?, b?) where v != b: return "\(v) (\(b))"
        case let (v?, _): return v
        case let (_, b?): return "build \(b)"
        default: return "source build"
        }
    }

    static func macOSVersionText() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let number = v.patchVersion == 0 ? "\(v.majorVersion).\(v.minorVersion)" : "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        return systemBuild().map { "\(number) (\($0))" } ?? number
    }

    static func macText() -> String {
        #if arch(arm64)
        let chip = "Apple silicon"
        #else
        let chip = "Intel"
        #endif
        return sysctlString("hw.model").map { "\($0), \(chip)" } ?? chip
    }

    static func filterText(status: FilterStatus, mode: OperatingMode) -> String {
        status.isFiltering ? "\(status.text), \(mode.title) mode" : status.text
    }

    private static func systemBuild() -> String? { sysctlString("kern.osversion") }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        let s = String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return s.isEmpty ? nil : s
    }

    /// Subsystems the app logs under: its bundle identifier, and the fixed one the model uses.
    static var appLogSubsystems: [String] { Array(Set([FilterIPC.appBundleID, "io.egron.app"])) }

    /// Recent lines this process logged under the given subsystems. Values logged as private stay redacted.
    nonisolated static func recentLog(subsystems: [String]) -> [String] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return [] }
        let since = store.position(date: Date().addingTimeInterval(-Double(logWindowMinutes * 60)))
        let predicate = NSPredicate(format: "subsystem IN %@", subsystems)
        guard let entries = try? store.getEntries(at: since, matching: predicate) else { return [] }
        let time = Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
        let lines = entries.compactMap { $0 as? OSLogEntryLog }.map { entry in
            "\(entry.date.formatted(time)) [\(entry.category)] \(entry.composedMessage)"
        }
        return Array(lines.suffix(logLineLimit))
    }
}
