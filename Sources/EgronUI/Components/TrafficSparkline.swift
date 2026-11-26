import SwiftUI
import Charts
import EgronCore

/// Area + line chart of incoming (blue) and outgoing (orange) traffic. No axes; meant for strips and tiles.
public struct TrafficSparkline: View {
    let samples: [TrafficSample]
    let height: CGFloat

    public init(samples: [TrafficSample], height: CGFloat = 64) { self.samples = samples; self.height = height }

    public var body: some View {
        Chart {
            ForEach(samples) { s in
                AreaMark(x: .value("Time", s.bucketStart), y: .value("Bytes", Double(s.bytesIn)), series: .value("Direction", "In"))
                    .foregroundStyle(Theme.incoming.opacity(0.18)).interpolationMethod(.monotone)
                LineMark(x: .value("Time", s.bucketStart), y: .value("Bytes", Double(s.bytesIn)), series: .value("Direction", "In"))
                    .foregroundStyle(Theme.incoming).interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 1.5))
                AreaMark(x: .value("Time", s.bucketStart), y: .value("Bytes", Double(s.bytesOut)), series: .value("Direction", "Out"))
                    .foregroundStyle(Theme.outgoing.opacity(0.22)).interpolationMethod(.monotone)
                LineMark(x: .value("Time", s.bucketStart), y: .value("Bytes", Double(s.bytesOut)), series: .value("Direction", "Out"))
                    .foregroundStyle(Theme.outgoing).interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 1.5))
            }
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
        return "\(Formatting.bytes(i)) received, \(Formatting.bytes(o)) sent"
    }
}

#Preview("Sparkline") {
    let m = AppModel.preview
    TrafficSparkline(samples: m.trafficSeries(for: .h1)).padding().frame(width: 520)
}
