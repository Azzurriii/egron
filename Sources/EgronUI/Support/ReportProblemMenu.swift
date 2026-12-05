import SwiftUI
import AppKit
import EgronCore

/// "Report a Problem" submenu, for the Help menu and the menu bar panel's menu. Opens a filled-in GitHub issue or
/// email; nothing is sent by Egron itself.
public struct ReportProblemMenu: View {
    let model: AppModel
    let destinations: ReportDestinations

    public init(model: AppModel, destinations: ReportDestinations = .main) {
        self.model = model
        self.destinations = destinations
    }

    public var body: some View {
        Menu("Report a Problem") {
            if let base = destinations.issuesURL {
                Button("On GitHub…") { open(report.issueURL(base: base)) }
            }
            if let address = destinations.supportEmail {
                Button("By Email…") { open(report.mailURL(to: address)) }
            }
            if destinations.issuesURL != nil || destinations.supportEmail != nil { Divider() }
            Button("Copy Diagnostics") { copyDiagnostics() }
            if let contact = destinations.contactURL {
                Divider()
                Button("Contact and Help…") { open(contact) }
            }
        }
    }

    private var report: ProblemReport { .current(status: model.status, mode: model.mode) }

    private func open(_ url: URL?) {
        guard let url else { return }
        NSWorkspace.shared.open(url)
    }

    private func copyDiagnostics() {
        let report = report
        let subsystems = ProblemReport.appLogSubsystems
        Task {
            let log = await Task.detached(priority: .userInitiated) { ProblemReport.recentLog(subsystems: subsystems) }.value
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report.diagnostics(log: log), forType: .string)
        }
    }
}
