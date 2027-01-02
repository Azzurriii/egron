import SwiftUI
import EgronCore

struct RuleImpactSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let draft: Rule
    @State private var flows: ArraySlice<Connection> = []
    @State private var changes: [RuleEngine.ActionChange]?
    @State private var apps = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack {
                Text("Preview Impact").font(.title2.bold())
                Spacer()
                Text("Last 7 days").foregroundStyle(.secondary)
            }
            if let changes {
                HStack {
                    LabeledContent("Affected Flows", value: Formatting.count(changes.count))
                    Divider().frame(height: 16)
                    LabeledContent("Applications", value: Formatting.count(apps))
                }.fixedSize()
                if flows.isEmpty {
                    ContentUnavailableView("No Connections in This Range", systemImage: "network")
                } else if changes.isEmpty {
                    ContentUnavailableView("No Decisions Would Change", systemImage: "equal.circle")
                } else {
                    Table(changes) {
                        TableColumn("Application") { Text(verbatim: flows[$0.id].app.name) }
                        TableColumn("Server") { Text(verbatim: flows[$0.id].endpoint.displayHost) }
                        TableColumn("Port") { Text(verbatim: String(flows[$0.id].endpoint.port)) }.width(55)
                        TableColumn("Before") { Text($0.before.localizedTitle) }
                        TableColumn("After") { Text($0.after.localizedTitle).bold() }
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
        .frame(width: 700, height: 440)
        .task {
            let recent = model.connectionsSince(model.clock().addingTimeInterval(-7 * 86400))
            let config = model.engineConfiguration
            let evaluator = model.evaluator ?? RuleEngineEvaluator()
            let draft = draft
            let work = Task.detached(priority: .userInitiated) {
                let engine = evaluator.engine(for: config)
                let rows = try await engine.impact(of: draft, on: recent)
                return (rows, Set(rows.lazy.map { recent[$0.id].app.id }).count)
            }
            await withTaskCancellationHandler {
                guard let result = try? await work.value, !Task.isCancelled else { return }
                flows = recent
                apps = result.1
                changes = result.0
            } onCancel: { work.cancel() }
        }
    }
}
