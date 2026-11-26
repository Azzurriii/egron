import Foundation
import EgronCore

/// Display model for the main chart: the report's samples with the end of every bucket, computed once per
/// refresh (never in `body`).
struct TrafficChartData: Equatable {
    struct Bucket: Identifiable, Equatable {
        let sample: TrafficSample
        let end: Date
        var id: Date { sample.bucketStart }
        var start: Date { sample.bucketStart }
        var received: Double { Double(sample.bytesIn) }
        var sent: Double { Double(sample.bytesOut) }
        var total: Double { received + sent }
        /// Where the hover marker and the denied dot are anchored.
        var middle: Date { start.addingTimeInterval(end.timeIntervalSince(start) / 2) }
        /// Bar extent: the bucket minus a small gap on both sides.
        var barStart: Date { start.addingTimeInterval(end.timeIntervalSince(start) * 0.08) }
        var barEnd: Date { end.addingTimeInterval(-end.timeIntervalSince(start) * 0.08) }
    }

    let range: TrafficRange
    let buckets: [Bucket]
    /// True when any bucket recorded denied connections.
    let hasDenied: Bool
    /// True when any bucket moved data.
    let hasBytes: Bool

    init(range: TrafficRange, samples: [TrafficSample], calendar: Calendar = .current) {
        self.range = range
        let sorted = samples.sorted { $0.bucketStart < $1.bucketStart }
        var out: [Bucket] = []
        out.reserveCapacity(sorted.count)
        for (i, s) in sorted.enumerated() {
            let end: Date
            if i + 1 < sorted.count { end = sorted[i + 1].bucketStart }
            else {
                switch range {
                case .m12: end = calendar.date(byAdding: .month, value: 1, to: s.bucketStart) ?? s.bucketStart.addingTimeInterval(2_592_000)
                case .d7, .d30: end = calendar.date(byAdding: .day, value: 1, to: s.bucketStart) ?? s.bucketStart.addingTimeInterval(86_400)
                default: end = s.bucketStart.addingTimeInterval(TimeInterval(range.resolution.rawValue))
                }
            }
            out.append(Bucket(sample: s, end: end))
        }
        buckets = out
        hasDenied = sorted.contains { $0.denied > 0 }
        hasBytes = sorted.contains { $0.bytesIn + $0.bytesOut > 0 }
    }

    /// The visible time span.
    var domain: ClosedRange<Date>? {
        guard let first = buckets.first, let last = buckets.last else { return nil }
        return first.start ... last.end
    }

    /// The bucket containing `date` (nil outside the plotted span).
    func bucket(at date: Date) -> Bucket? {
        buckets.first { $0.start <= date && date < $0.end }
    }

    // MARK: Formatting per range

    /// "Tue 14:00", "Nov 2026", "14:05:10": the tooltip heading for a bucket.
    func title(for bucket: Bucket) -> String {
        let d = bucket.start
        switch range {
        case .m5: return d.formatted(.dateTime.hour().minute().second())
        case .m15, .h1: return d.formatted(.dateTime.hour().minute())
        case .h24: return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
        case .d7, .d30: return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        case .m12: return d.formatted(.dateTime.month(.wide).year())
        }
    }

    /// X-axis tick layout for the range.
    var axis: (component: Calendar.Component, count: Int, centered: Bool) {
        switch range {
        case .m5: (.minute, 1, false)
        case .m15: (.minute, 3, false)
        case .h1: (.minute, 10, false)
        case .h24: (.hour, 4, false)
        case .d7: (.day, 1, true)
        case .d30: (.day, 5, false)
        case .m12: (.month, 1, true)
        }
    }

    var axisLabel: Date.FormatStyle {
        switch range {
        case .m5, .m15, .h1, .h24: .dateTime.hour().minute()
        case .d7: .dateTime.weekday(.abbreviated)
        case .d30: .dateTime.day().month(.abbreviated)
        case .m12: .dateTime.month(.abbreviated)
        }
    }

    /// Spoken/short label for accessibility ("Tue 14 Nov", "14:05").
    func accessibilityLabel(for bucket: Bucket) -> String { title(for: bucket) }
}
