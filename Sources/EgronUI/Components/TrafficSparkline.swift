import SwiftUI
import Charts
import EgronCore

public struct TrafficSparkline: View {
    let samples: [TrafficSample]
    let height: CGFloat
    let selection: ClosedRange<Date>?
    /// Set to let a drag across the chart choose a span, rounded out to whole samples.
    let onSelect: ((ClosedRange<Date>) -> Void)?
    @State private var draft: ClosedRange<Date>?

    public init(samples: [TrafficSample], height: CGFloat = 64, selection: ClosedRange<Date>? = nil,
                onSelect: ((ClosedRange<Date>) -> Void)? = nil) {
        self.samples = samples; self.height = height; self.selection = selection; self.onSelect = onSelect
    }

    public var body: some View {
        if let onSelect {
            chart.modifier(ChartRangeSelection(draft: $draft, selection: selection) { onSelect(snapped($0)) })
        } else {
            chart
        }
    }

    private var domain: ClosedRange<Date>? {
        guard let first = samples.first?.bucketStart, let last = samples.last?.bucketStart, first < last else { return nil }
        return first ... last
    }

    /// Each point stands for the sample that starts there, so a span covers whole samples.
    private func snapped(_ range: ClosedRange<Date>) -> ClosedRange<Date> {
        let starts = samples.map(\.bucketStart)
        guard starts.count > 1 else { return range }
        let step = starts[1].timeIntervalSince(starts[0])
        let lower = starts.last { $0 <= range.lowerBound } ?? range.lowerBound
        let upper = starts.first { $0 > range.upperBound } ?? (starts[starts.count - 1].addingTimeInterval(step))
        return lower ... max(upper, lower.addingTimeInterval(step))
    }

    private var chart: some View {
        Chart {
            if let shown = TimeSelection.clamped(draft ?? selection, to: domain) {
                RectangleMark(xStart: .value("Start", shown.lowerBound), xEnd: .value("End", shown.upperBound))
                    .foregroundStyle(Color.accentColor.opacity(0.14))
            }
            AreaPlot(samples, x: .value("Time", \.bucketStart), y: .value("Bytes", \.bytesIn), series: .value("Direction", \.inboundSeries))
                .foregroundStyle(Theme.incoming.opacity(0.18)).interpolationMethod(.monotone)
            LinePlot(samples, x: .value("Time", \.bucketStart), y: .value("Bytes", \.bytesIn), series: .value("Direction", \.inboundSeries))
                .foregroundStyle(Theme.incoming).interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 1.5))
            AreaPlot(samples, x: .value("Time", \.bucketStart), y: .value("Bytes", \.bytesOut), series: .value("Direction", \.outboundSeries))
                .foregroundStyle(Theme.outgoing.opacity(0.22)).interpolationMethod(.monotone)
            LinePlot(samples, x: .value("Time", \.bucketStart), y: .value("Bytes", \.bytesOut), series: .value("Direction", \.outboundSeries))
                .foregroundStyle(Theme.outgoing).interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 1.5))
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .frame(height: height)
        .accessibilityLabel("Traffic over time")
        .accessibilityValue(summary)
    }

    private var summary: String {
        let i = samples.reduce(0) { $0 + $1.bytesIn }, o = samples.reduce(0) { $0 + $1.bytesOut }
        return String(localized: "\(Formatting.bytes(i)) received, \(Formatting.bytes(o)) sent")
    }
}

// Swift Charts needs distinct series keys to keep the two paths and their styles separate.
private extension TrafficSample {
    var inboundSeries: String { "In" }
    var outboundSeries: String { "Out" }
}

#Preview("Sparkline") {
    let m = AppModel.preview
    TrafficSparkline(samples: m.trafficSeries(for: .h1)).padding().frame(width: 520)
}
