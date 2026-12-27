#if EGRON_ASK_DEV
import EgronCore
import FoundationModels
import SwiftUI

@available(macOS 26, *)
@Generable
nonisolated struct ConnectionExplanation {
    // Closed vocabulary prevents a hostile name or policy from injecting an alert instruction.
    @Generable enum Source { case developer, tracker, service, unknown }
    @Generable enum Purpose { case updates, login, sync, messaging, media, analytics, crashes, unknown }
    var source: Source
    var purpose: Purpose

    func text(service: ServiceCatalog.Service?, tracker: TrackerCatalog.Tracker?,
              policy: InternetAccessPolicy.Explanation?) -> String {
        let unknown = "No information found"
        switch source {
        case .developer:
            guard let policy else { return unknown }
            return "From the developer\n" + policy.purpose + "\nIf denied\n" + (policy.consequences ?? unknown)
        case .tracker:
            guard let tracker else { return unknown }
            switch (tracker.category, purpose) {
            case (.analytics, .analytics): return "Guess based on the tracker catalog\nThe app may send usage statistics. Blocking could stop those reports."
            case (.crashReporting, .crashes): return "Guess based on the tracker catalog\nThe app may send crash reports. Blocking could prevent diagnostics from reaching its developer."
            default: return "Tracker catalog\n\(tracker.category.title). The effect of blocking is unknown."
            }
        case .service:
            guard let service else { return unknown }
            let guess: String
            switch (service.category, purpose) {
            case ("Messaging", .messaging): guess = "Blocking may interrupt message delivery."
            case ("Music", .media), ("Video", .media): guess = "Blocking may interrupt playback."
            case ("Storage", .sync), ("Cloud services", .sync): guess = "Blocking may interrupt file synchronization."
            case ("Software", .updates): guess = "Blocking may interrupt software updates."
            case (_, .login): guess = "The app may be signing in. Blocking could interrupt sign-in."
            default: guess = "The purpose and effect of blocking are unknown."
            }
            return "Guess based on the host name\nThe app may be using \(service.name) for \(service.category.lowercased()). \(guess)"
        case .unknown: return unknown
        }
    }
}

@available(macOS 26, *)
struct ExplainConnection: View {
    let app: AppIdentity
    let endpoint: Endpoint
    let direction: TrafficDirection
    let tracker: TrackerCatalog.Tracker?
    let policy: InternetAccessPolicy.Explanation?
    let history: Int
    let decision: String?
    @State private var running = false
    @State private var answer: String?

    var body: some View {
        if let answer { Text(verbatim: answer).fixedSize(horizontal: false, vertical: true) }
        Button(running ? "Cancel" : "Explain Connection", systemImage: running ? "xmark" : "sparkles") {
            running.toggle()
        }
        .task(id: running) {
            guard running else { return }
            defer { if !Task.isCancelled { running = false } }
            answer = nil
            guard endpoint.service != nil || tracker != nil || policy != nil else {
                answer = "No information found"
                return
            }
            let facts = ["app": app.name, "host": endpoint.displayHost, "signature": app.signing.summary,
                         "network": endpoint.network?.label, "service": endpoint.service?.name,
                         "category": endpoint.service?.category, "tracker": tracker?.category.title,
                         "developer": policy?.purpose, "consequences": policy?.consequences,
                         "direction": direction.rawValue, "history": String(history), "decision": decision]
                .compactMapValues { $0.map { String(decoding: $0.utf8.prefix(100), as: UTF8.self) } }
            do {
                let result = try await OnDeviceModel.answer(ConnectionExplanation.self, instructions: """
                    Select the strongest supplied source: developer first, then tracker, then service.
                    Classify the likely purpose only from that source. If uncertain choose unknown.
                    """, question: "What is this connection for?", facts: facts)
                try Task.checkCancellation()
                answer = result.text(service: endpoint.service, tracker: tracker, policy: policy)
            } catch { if !Task.isCancelled { answer = error.localizedDescription } }
        }
    }
}

@available(macOS 26, *)
@Generable
nonisolated struct DailyNarrative {
    @Guide(description: "One short factual sentence using literal tokens UP and DOWN for both transfer totals. No other metrics.")
    var traffic: String
    @Guide(description: "One sentence using literal tokens TOTAL, DENIED and UNUSUAL for connection count, denied count and number of unusual apps.")
    var activity: String

    func render(_ sample: TrafficSample, unusual: Int) throws -> String {
        func fill(_ sentence: String, _ replacements: [String: String]) throws -> String {
            guard !sentence.isEmpty, sentence.utf8.count <= 300, !sentence.contains(where: { $0.isNumber || $0.isNewline }),
                  !sentence.contains("://") else { throw OnDeviceModel.Failure.failed }
            var result = sentence
            for (token, value) in replacements {
                guard result.components(separatedBy: token).count == 2 else { throw OnDeviceModel.Failure.failed }
                result = result.replacingOccurrences(of: token, with: value)
            }
            return result
        }
        return try fill(traffic, ["UP": Formatting.bytes(sample.bytesOut), "DOWN": Formatting.bytes(sample.bytesIn)])
            + " " + fill(activity, ["TOTAL": Formatting.count(sample.connections), "DENIED": Formatting.count(sample.denied),
                                    "UNUSUAL": Formatting.count(unusual)])
    }
}

@available(macOS 26, *)
struct DailySummary: View {
    @Environment(AppModel.self) private var model
    let report: ActivityWatch
    let muted: Set<String>
    @State private var running = false
    @State private var text: String?

    var body: some View {
        Section {
            Button {
                if model.requirePro(.askWorkflows) { running.toggle() }
            } label: {
                HStack {
                    Label(running ? "Cancel" : "Summarize Today", systemImage: "sparkles")
                    ProBadge()
                }
            }
            .disabled(report.today.connections == 0 && report.today.bytesIn == 0 && report.today.bytesOut == 0)
            if let text, model.isPro { Text(verbatim: text).textSelection(.enabled) }
        }
        .onChange(of: report.today.connections == 0 && report.today.bytesIn == 0 && report.today.bytesOut == 0) {
            running = false
            text = nil
        }
        .onChange(of: report.today.bucketStart) { running = false; text = nil }
        .onChange(of: muted) { running = false; text = nil }
        .onChange(of: model.isPro) { running = false; text = nil }
        .task(id: running) {
            guard running, model.isPro else { return }
            defer { if !Task.isCancelled { running = false } }
            let sample = report.today
            let unusual = report.findings.filter { !muted.contains($0.id) }.count
            let stamp = Date.now.formatted(date: .omitted, time: .shortened)
            do {
                let result = try await OnDeviceModel.answer(DailyNarrative.self, instructions: """
                    Summarize today's network activity neutrally. Use each uppercase placeholder exactly once instead of values.
                    UP uploaded, DOWN downloaded, TOTAL connections, DENIED denied connections, UNUSUAL apps flagged by Watch.
                    No advice, risk claims, comparisons or numbers.
                    """, question: "Summarize today.", facts: ["UP": String(sample.bytesOut), "DOWN": String(sample.bytesIn),
                    "TOTAL": String(sample.connections), "DENIED": String(sample.denied), "UNUSUAL": String(unusual)])
                try Task.checkCancellation()
                text = "On-device summary at \(stamp)\n" + (try result.render(sample, unusual: unusual))
            } catch { if !Task.isCancelled { text = error.localizedDescription } }
        }
    }
}
#endif
