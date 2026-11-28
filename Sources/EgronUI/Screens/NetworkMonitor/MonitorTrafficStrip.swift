import SwiftUI
import EgronCore

/// Live In/Out rates, the time-range picker and the traffic chart.
struct MonitorTrafficStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let rangeSelection = Binding(get: { model.monitorRange }, set: { (new: TrafficRange) in
            if model.isRangeAvailable(new) { model.monitorRange = new } else { model.requirePro(.longHistory) }
        })
        // The model refreshes this series for any view that reads it, at most once a second and only on a change.
        let samples = model.trafficSeries(for: model.monitorRange)
        let hasTraffic = samples.contains { $0.bytesIn > 0 || $0.bytesOut > 0 }
        Card(padding: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack(spacing: Theme.Spacing.l) {
                    RateLegend(title: "In", rate: model.liveInRate, color: Theme.incoming)
                    RateLegend(title: "Out", rate: model.liveOutRate, color: Theme.outgoing)
                    Spacer()
                    Picker("Time range", selection: rangeSelection) {
                        ForEach(TrafficRange.monitorRanges) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Time range")
                    ProBadge()
                }
                if hasTraffic {
                    TrafficSparkline(samples: samples, height: 64)
                } else {
                    Text("No traffic recorded in this range")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).frame(height: 64)
                }
            }
        }
    }
}

private struct RateLegend: View {
    let title: String, rate: Double, color: Color
    var body: some View {
        HStack(spacing: Theme.Spacing.xs + 2) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color).frame(width: 8, height: 8)
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(Formatting.rate(rate)).font(.callout.weight(.semibold)).tabularNumbers()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title == "In" ? "Incoming" : "Outgoing") \(Formatting.rate(rate))")
    }
}
