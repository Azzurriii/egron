import SwiftUI
import EgronCore

struct ConnectionFacts: View {
    @Environment(AppModel.self) private var model
    let app: AppIdentity
    let endpoint: Endpoint
    let direction: TrafficDirection
    var decision: String?
    @State private var showing = false
    @State private var policy: InternetAccessPolicy.Explanation?
    @State private var loaded = false

    var body: some View {
        Button("Connection Details", systemImage: "info.circle") { showing.toggle() }
            .buttonStyle(.link)
            .popover(isPresented: $showing) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(verbatim: endpoint.displayHost).font(.headline)
                        #if EGRON_ASK_DEV
                        if #available(macOS 26, *), model.canAsk, loaded {
                            ExplainConnection(app: app, endpoint: endpoint, direction: direction, tracker: tracker,
                                              policy: policy, history: connectionCount, decision: decision)
                        }
                        #endif
                        if let service = endpoint.service {
                            fact("Based on host name", "\(service.name), \(service.company), \(service.category)")
                        }
                        if let network = endpoint.network { fact("Network", network.label) }
                        if let tracker { fact("Tracker catalog", tracker.name) }
                        if let policy {
                            fact("From the developer", policy.purpose)
                            if let impact = policy.consequences { fact("If denied, according to the developer", impact) }
                        } else if !loaded {
                            ProgressView().controlSize(.small)
                        } else if endpoint.service == nil && tracker == nil && endpoint.network == nil {
                            Text("No information found").foregroundStyle(.secondary)
                        }
                        fact("Code signature", app.signing.summary)
                        let count = connectionCount
                        if count > 0 { fact("From your history", "\(Formatting.count(count)) connections from \(app.name) to this server") }
                        if let decision { fact("Recorded decision", decision) }
                    }
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .frame(width: 340, height: 320)
                .task {
                    loaded = false
                    policy = nil
                    let result = await DeveloperPolicies.shared.explanation(app: app, endpoint: endpoint, direction: direction)
                    guard !Task.isCancelled else { return }
                    policy = result
                    loaded = true
                }
            }
    }

    private var tracker: TrackerCatalog.Tracker? {
        direction == .outgoing ? model.trackerCatalog.match(host: endpoint.host)?.tracker : nil
    }

    private var connectionCount: Int {
        model.connections.reduce(0) {
            $0 + ($1.app.id == app.id && $1.endpoint.displayHost == endpoint.displayHost && $1.direction == direction ? $1.connectionCount : 0)
        }
    }

    private func fact(_ source: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(source).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value).fixedSize(horizontal: false, vertical: true)
        }
    }
}
