import SwiftUI
import EgronCore

struct MonitorTrafficStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        // The model refreshes this series for any view that reads it, at most once a second and only on a change.
        let samples = model.trafficSeries(for: model.monitorRange)
        let hasTraffic = samples.contains { $0.bytesIn > 0 || $0.bytesOut > 0 }
        Card(padding: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack(spacing: Theme.Spacing.l) {
                    RateLegend(title: "In", label: "Incoming \(Formatting.rate(model.liveInRate))", rate: model.liveInRate, color: Theme.incoming)
                    RateLegend(title: "Out", label: "Outgoing \(Formatting.rate(model.liveOutRate))", rate: model.liveOutRate, color: Theme.outgoing)
                    Spacer()
                    Picker("Time range", selection: $model.monitorRange) {
                        ForEach(TrafficRange.monitorRanges) { Text($0.localizedLabel).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Time range")
                }
                if hasTraffic {
                    TrafficSparkline(samples: samples, height: 64, selection: model.timeSelection) { model.selectTime($0) }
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
    let title: LocalizedStringKey, label: LocalizedStringKey, rate: Double, color: Color
    var body: some View {
        HStack(spacing: Theme.Spacing.xs + 2) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color).frame(width: 8, height: 8)
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(Formatting.rate(rate)).font(.callout.weight(.semibold)).tabularNumbers()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }
}
