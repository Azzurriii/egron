import SwiftUI
import EgronCore

struct BlocklistReportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let list: Blocklist
    @State private var flows: [Connection] = []
    @State private var rows: [Blocklist.ReportMatch]?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack {
                Text(verbatim: list.name).font(.title2.bold())
                Spacer()
                if let rows { LabeledContent("Matches", value: Formatting.count(rows.count)).fixedSize() }
            }
            if let rows {
                if rows.isEmpty {
                    ContentUnavailableView("No Matching Connections", systemImage: "network")
                } else {
                    Table(rows) {
                        TableColumn("Application") { Text(verbatim: flows[$0.id].app.name) }
                        TableColumn("Server") { Text(verbatim: flows[$0.id].endpoint.displayHost) }
                        TableColumn("Matching Entry") { Text(verbatim: $0.entry) }
                        TableColumn("Action") { Text(flows[$0.id].verdict.action.localizedTitle) }
                        TableColumn("Last Seen") { Text(flows[$0.id].lastSeen, format: .dateTime.month().day().hour().minute()) }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding()
        .frame(width: 790, height: 460)
        .task(id: list.version) {
            let history = model.connections
            let list = list
            let work = Task.detached(priority: .userInitiated) { try await list.report(on: history) }
            await withTaskCancellationHandler {
                guard let result = try? await work.value, !Task.isCancelled else { return }
                flows = history
                rows = result
            } onCancel: { work.cancel() }
        }
    }
}
