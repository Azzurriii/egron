import SwiftUI
import Charts
import Accessibility
import EgronCore

struct TrafficChartCard: View {
    let data: TrafficChartData
    let title: LocalizedStringKey
    var selection: ClosedRange<Date>?
    /// Called with the span dragged across the chart, rounded out to whole bars.
    var onSelect: ((ClosedRange<Date>) -> Void)?
    @State private var hoverDate: Date?
    @State private var draft: ClosedRange<Date>?

    private static let received = String(localized: "Received")
    private static let sent = String(localized: "Sent")
    private static let denied = String(localized: "Denied attempts")

    private var selected: TrafficChartData.Bucket? { hoverDate.flatMap(data.bucket(at:)) }

    private var legendItems: [(name: String, color: Color)] {
        var items = [(Self.received, Theme.incoming), (Self.sent, Theme.outgoing)]
        if data.hasDenied { items.append((Self.denied, Theme.denied)) }
        return items
    }

    var body: some View {
        SectionCard(title) {
            HStack(spacing: Theme.Spacing.m) {
                ForEach(legendItems, id: \.name) { item in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(item.color).frame(width: 8, height: 8)
                        Text(item.name).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityHidden(true)
                }
            }
        } content: {
            if let onSelect {
                chart.modifier(ChartRangeSelection(draft: $draft, selection: selection) { onSelect(snapped($0)) })
                    .frame(height: 260)
            } else {
                chart.frame(height: 260)
            }
        }
    }

    private func snapped(_ range: ClosedRange<Date>) -> ClosedRange<Date> {
        let lower = data.bucket(at: range.lowerBound)?.start ?? range.lowerBound
        let upper = data.bucket(at: range.upperBound)?.end ?? range.upperBound
        return lower ... max(lower, upper)
    }

    private var chart: some View {
        let axis = data.axis
        return Chart {
            if let span = TimeSelection.clamped(draft ?? selection, to: data.domain) {
                RectangleMark(xStart: .value("Start", span.lowerBound), xEnd: .value("End", span.upperBound))
                    .foregroundStyle(Color.accentColor.opacity(0.14))
            }
            if let s = selected {
                RectangleMark(xStart: .value("Start", s.start), xEnd: .value("End", s.end))
                    .foregroundStyle(Color.primary.opacity(0.07))
                    .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) { tooltip(s) }
            }
            ForEach(data.buckets) { b in
                RectangleMark(xStart: .value("Start", b.barStart), xEnd: .value("End", b.barEnd),
                              yStart: .value("Bytes", 0), yEnd: .value("Received", b.received))
                    .foregroundStyle(by: .value("Series", Self.received))
                    .cornerRadius(1.5)
                RectangleMark(xStart: .value("Start", b.barStart), xEnd: .value("End", b.barEnd),
                              yStart: .value("Bytes", b.received), yEnd: .value("Total", b.total))
                    .foregroundStyle(by: .value("Series", Self.sent))
                    .cornerRadius(1.5)
                if b.sample.denied > 0 {
                    PointMark(x: .value("Time", b.middle), y: .value("Total", b.total))
                        .symbolSize(36)
                        .offset(y: -7)
                        .foregroundStyle(by: .value("Series", Self.denied))
                }
            }
        }
        .chartForegroundStyleScale(domain: legendItems.map(\.name), range: legendItems.map(\.color))
        .chartLegend(.hidden)
        .chartXScale(domain: data.domain ?? Date.now ... Date.now.addingTimeInterval(1))
        .chartXSelection(value: $hoverDate)
        .chartXAxis {
            AxisMarks(values: .stride(by: axis.component, count: axis.count)) { _ in
                AxisTick()
                AxisValueLabel(format: data.axisLabel, centered: axis.centered)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) { Text(Formatting.bytes(UInt64(max(0, v)))).monospacedDigit() }
                }
            }
        }
        .accessibilityChartDescriptor(TrafficChartDescriptor(data: data))
    }

    private func tooltip(_ b: TrafficChartData.Bucket) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(data.title(for: b)).font(.caption.weight(.semibold))
            tooltipRow("arrow.down", Self.received, Formatting.bytes(b.sample.bytesIn), Theme.incoming)
            tooltipRow("arrow.up", Self.sent, Formatting.bytes(b.sample.bytesOut), Theme.outgoing)
            Text([String(localized: "\(b.sample.connections) connections"),
                  b.sample.denied > 0 ? String(localized: "\(b.sample.denied) denied", comment: "Connections.") : nil].compactMap { $0 }.commaJoined)
                .font(.caption2).foregroundStyle(.secondary).tabularNumbers()
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous).strokeBorder(Theme.hairline.opacity(0.6)))
        .accessibilityHidden(true)
    }

    private func tooltipRow(_ symbol: String, _ name: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.caption2.weight(.bold)).foregroundStyle(color).frame(width: 10)
            Text(name).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).font(.caption.weight(.medium)).tabularNumbers()
        }
    }
}

struct TrafficChartDescriptor: AXChartDescriptorRepresentable {
    let data: TrafficChartData

    func makeChartDescriptor() -> AXChartDescriptor {
        let labels = data.buckets.map { data.accessibilityLabel(for: $0) }
        let top = max(data.buckets.map(\.total).max() ?? 0, 1)
        let x = AXCategoricalDataAxisDescriptor(title: String(localized: "Time"), categoryOrder: labels)
        let y = AXNumericDataAxisDescriptor(title: String(localized: "Data transferred"), range: 0 ... top, gridlinePositions: []) { Formatting.bytes(UInt64(max(0, $0))) }
        func series(_ name: String, _ value: (TrafficChartData.Bucket) -> Double) -> AXDataSeriesDescriptor {
            AXDataSeriesDescriptor(name: name, isContinuous: false,
                                   dataPoints: zip(labels, data.buckets).map { AXDataPoint(x: $0, y: value($1)) })
        }
        let totalIn = data.buckets.reduce(UInt64(0)) { $0 + $1.sample.bytesIn }
        let totalOut = data.buckets.reduce(UInt64(0)) { $0 + $1.sample.bytesOut }
        return AXChartDescriptor(title: String(localized: "Data over Time"),
                                 summary: [String(localized: "\(Formatting.bytes(totalIn)) received", comment: "The value is an amount of data."),
                                           String(localized: "\(Formatting.bytes(totalOut)) sent", comment: "The value is an amount of data."), data.range.localizedPhrase].commaJoined,
                                 xAxis: x, yAxis: y, additionalAxes: [],
                                 series: [series(String(localized: "Received"), \.received), series(String(localized: "Sent"), \.sent)])
    }

    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {}
}
