import Foundation
import Testing
import EgronCore
@testable import EgronUI

@MainActor
@Suite("Problem report") struct ProblemReportTests {
    private let report = ProblemReport(appVersion: "1.5.0 (9)", macOSVersion: "15.3.1 (24D70)", mac: "Mac14,2, Apple silicon", filter: "Filter active, Alert mode")

    private func query(_ url: URL?) -> [String: String] {
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    @Test func issueURLFillsTheFormFields() throws {
        let url = report.issueURL(base: URL(string: "https://github.com/Azzurriii/egron/issues/new")!)
        let q = query(url)
        #expect(url?.host == "github.com")
        #expect(url?.path == "/Azzurriii/egron/issues/new")
        #expect(q["template"] == "bug.yml")
        #expect(q["version"] == "1.5.0 (9)")
        #expect(q["macos"] == "15.3.1 (24D70)")
        #expect(q["mac"] == "Mac14,2, Apple silicon")
        #expect(q["filter"] == "Filter active, Alert mode")
    }

    @Test func issueTemplateHasEveryFieldTheURLFills() throws {
        let template = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".github/ISSUE_TEMPLATE/\(ProblemReport.issueTemplate)")
        let text = try String(contentsOf: template, encoding: .utf8)
        for id in ["version", "macos", "mac", "filter"] {
            #expect(text.contains("id: \(id)\n"), "bug.yml has no field \(id)")
        }
    }

    @Test func mailURLAddressesTheSupportEmailWithTheFacts() throws {
        let url = try #require(report.mailURL(to: "support@example.org"))
        #expect(url.scheme == "mailto")
        #expect(url.absoluteString.hasPrefix("mailto:support@example.org?"))
        let q = query(url)
        #expect(q["subject"] == "Egron problem report")
        #expect(q["body"]?.contains("Egron: 1.5.0 (9)") == true)
        #expect(q["body"]?.contains("Filter: Filter active, Alert mode") == true)
    }

    @Test func mailURLKeepsPlusSigns() throws {
        let plus = ProblemReport(appVersion: "1.0+beta", macOSVersion: "15.0", mac: "Intel", filter: "Filter off: not protecting")
        let url = try #require(plus.mailURL(to: "a@b.c"))
        #expect(url.absoluteString.contains("1.0%2Bbeta"))
    }

    @Test func destinationsComeFromInfoPlist() {
        let set = ReportDestinations(infoDictionary: [
            "EgronIssuesURL": "https://github.com/o/r/issues/new",
            "EgronSupportEmail": "support@example.org",
            "EgronContactURL": "https://example.org/contact",
        ])
        #expect(set.issuesURL?.absoluteString == "https://github.com/o/r/issues/new")
        #expect(set.supportEmail == "support@example.org")
        #expect(set.contactURL?.absoluteString == "https://example.org/contact")
    }

    @Test func unsetOrInvalidDestinationsAreHidden() {
        #expect(ReportDestinations(infoDictionary: nil) == ReportDestinations(issuesURL: nil, supportEmail: nil))
        #expect(ReportDestinations(infoDictionary: ["EgronIssuesURL": "", "EgronSupportEmail": ""]) == ReportDestinations(issuesURL: nil, supportEmail: nil))
        #expect(ReportDestinations(infoDictionary: ["EgronIssuesURL": "$(EGRON_ISSUES_URL)", "EgronSupportEmail": "$(EGRON_SUPPORT_EMAIL)"]) == ReportDestinations(issuesURL: nil, supportEmail: nil))
        #expect(ReportDestinations(infoDictionary: ["EgronIssuesURL": "http://example.org", "EgronSupportEmail": "nobody", "EgronContactURL": "ftp://example.org"]) == ReportDestinations(issuesURL: nil, supportEmail: nil))
    }

    @Test func versionText() {
        #expect(ProblemReport.appVersionText(["CFBundleShortVersionString": "1.5.0", "CFBundleVersion": "9"]) == "1.5.0 (9)")
        #expect(ProblemReport.appVersionText(["CFBundleShortVersionString": "1.5.0", "CFBundleVersion": "1.5.0"]) == "1.5.0")
        #expect(ProblemReport.appVersionText(nil) == "source build")
    }

    @Test func filterTextNamesTheModeOnlyWhileFiltering() {
        #expect(ProblemReport.filterText(status: .active, mode: .silentDeny) == "Filter active, Silent Deny mode")
        #expect(ProblemReport.filterText(status: .monitoringOnly, mode: .alert) == "Monitoring only: not filtering")
    }

    @Test func diagnosticsAddsTheLogOnlyWhenThereIsOne() {
        #expect(report.diagnostics(log: []) == report.facts)
        let text = report.diagnostics(log: ["12:00:00 [model] started"])
        #expect(text.hasPrefix(report.facts))
        #expect(text.hasSuffix("12:00:00 [model] started"))
    }

    @Test func thisMacIsDescribed() {
        #expect(!ProblemReport.macOSVersionText().isEmpty)
        #expect(ProblemReport.macText().contains("Apple silicon") || ProblemReport.macText().contains("Intel"))
    }
}
