import AppKit
import SwiftUI
import EgronCore

/// Whole-system upload and download rates in bytes per second.
public struct RatePoint: Sendable, Hashable {
    public var received: Double
    public var sent: Double
}

enum MenuBarSpeedImage {
    struct Layout: Hashable {
        var rates: Bool
        var graph: MenuBarGraphShape?
        var mode: Bool
        var monochrome = false
        var usesLiveRate: Bool { rates || graph == .trafficMeter }

        init(rates: Bool, graph: MenuBarGraphShape?, mode: Bool = false) {
            self.rates = rates || graph == nil
            self.graph = graph
            self.mode = mode
        }

        init(_ settings: AppSettings) {
            self.init(rates: settings.menuBarShowsRates, graph: settings.menuBarShowsGraph ? settings.menuBarGraphShape : nil,
                      mode: settings.menuBarShowsMode)
            monochrome = settings.menuBarMonochrome
        }
    }

    static let stepCount = 10
    static let activitySecondsPerStep = 30
    static let secondsPerStep = 3
    static let historyLength = stepCount * secondsPerStep

    private static let height: CGFloat = 22
    private static let rowHeight = height / 2
    private static let graphInset: CGFloat = 1
    private static let centerGap: CGFloat = 1
    private static let graphRowHeight = rowHeight - graphInset - centerGap / 2
    private static let graphWidth: CGFloat = 56
    private static let activityPitch: CGFloat = 4
    private static let activityWidth = CGFloat(stepCount) * activityPitch - 1
    // Fixed thresholds in bytes per second keep a steady transfer at the same level as history scrolls.
    private static let meterThresholds: [Double] = [
        0, 2_000, 5_000, 15_000, 50_000, 150_000, 500_000, 1_500_000, 5_000_000, 15_625_000
    ]
    private static let barPitch = graphWidth / CGFloat(stepCount)
    private static let barWidth = (barPitch * 0.7).rounded()
    private static let symbolWidth: CGFloat = 16
    private static let gap: CGFloat = 4
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    private static let unitFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private static let valueWidth = widest(["999", "99.9"], font: valueFont)
    private static let unitWidth = widest(["B/s", "KB/s", "MB/s", "GB/s", "TB/s", "PB/s"], font: unitFont)
    private static var ratesWidth: CGFloat { valueWidth + 2 + unitWidth }

    private static func columns(_ layout: Layout) -> (graph: CGFloat?, rates: CGFloat?, mode: CGFloat?, width: CGFloat) {
        var x: CGFloat = 0
        func place(_ shown: Bool, _ width: CGFloat) -> CGFloat? {
            guard shown else { return nil }
            if x > 0 { x += gap }
            defer { x += width }
            return x
        }
        let graph = place(layout.graph != nil, layout.graph == .activityBars ? activityWidth : graphWidth)
        let rates = place(layout.rates, ratesWidth)
        let mode = place(layout.mode, symbolWidth)
        return (graph, rates, mode, x)
    }

    static func width(_ layout: Layout) -> CGFloat { columns(layout).width }

    static func image(history: [RatePoint], current: RatePoint, layout: Layout, mode: OperatingMode,
                      status: FilterStatus, paused: Bool) -> NSImage {
        let columns = columns(layout)
        let filtering = status.isFiltering
        let steps: [RatePoint]
        switch layout.graph {
        case .activityBars: steps = Array(history.suffix(stepCount))
        case .lines, .bars, .stream: steps = Self.steps(history)
        case .trafficMeter, nil: steps = []
        }
        let image = NSImage(size: NSSize(width: columns.width, height: height), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            if paused {
                ctx.setAlpha(0.4)
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            }
            if let x = columns.graph, let shape = layout.graph {
                let colors: GraphColors = layout.monochrome
                    ? (.black.withAlphaComponent(0.62), .black)
                    : (NSColor(Theme.outgoing), NSColor(Theme.incoming))
                switch shape {
                case .lines: drawLines(x: x, steps: steps, colors: colors)
                case .stream: drawStream(x: x, steps: steps, colors: colors)
                case .bars: drawBars(x: x, steps: steps, colors: colors)
                case .activityBars: drawActivityBars(x: x, steps: steps, colors: layout.monochrome ? nil : colors)
                case .trafficMeter: drawMeter(x: x, rate: current, colors: colors)
                }
            }
            if let x = columns.rates {
                drawRates(current, x: x, center: layout.mode)
            }
            if let x = columns.mode { drawSymbol(mode, x: x, filtering: filtering) }
            if paused { ctx.endTransparencyLayer() }
            return true
        }
        image.isTemplate = layout.monochrome
        let rate = layout.usesLiveRate ? current : steps.last ?? RatePoint(received: 0, sent: 0)
        image.accessibilityDescription = accessibilityText(received: rate.received, sent: rate.sent,
                                                           mode: layout.mode ? mode : nil, status: status, paused: paused)
        return image
    }

    static func accessibilityText(received: Double, sent: Double, mode: OperatingMode?, status: FilterStatus, paused: Bool) -> String {
        let parts = ["Egron", mode.map { NSLocalizedString($0.title, comment: "Operating mode") }, paused ? String(localized: "Protection paused") : status.localizedText,
                     String(localized: "upload \(Formatting.rate(sent))"), String(localized: "download \(Formatting.rate(received))")]
        return parts.compactMap { $0 }.joined(separator: ", ")
    }

    private typealias GraphColors = (outgoing: NSColor, incoming: NSColor)

    private static func drawRates(_ rate: RatePoint, x: CGFloat, center: Bool) {
        let rows = [Formatting.rateParts(rate.sent), Formatting.rateParts(rate.received)]
        // Keep the leading digits aligned and share spare space with the mode icon.
        let used = rows.map { width($0.value, font: valueFont) + 2 + width($0.unit, font: unitFont) }.max() ?? 0
        let left = x + (center ? min(gap, max(0, (ratesWidth - used) / 2).rounded()) : 0)
        for (index, parts) in rows.enumerated() {
            let top = CGFloat(index) * rowHeight
            draw(parts.value, font: valueFont, x: left, top: top)
            draw(parts.unit, font: unitFont, x: left + width(parts.value, font: valueFont) + 2, top: top)
        }
    }

    private static func drawSymbol(_ mode: OperatingMode, x: CGFloat, filtering: Bool) {
        let color = filtering ? NSColor(mode.tint) : .labelColor
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let symbol = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        symbol.draw(in: NSRect(x: x + (symbolWidth - symbol.size.width) / 2, y: (height - symbol.size.height) / 2,
                               width: symbol.size.width, height: symbol.size.height))
    }

    private static func drawLines(x: CGFloat, steps: [RatePoint], colors: GraphColors) {
        let lineWidth: CGFloat = 1.2
        let rows = [(graphInset, steps.map(\.sent), colors.outgoing),
                    (rowHeight + centerGap / 2, steps.map(\.received), colors.incoming)]
        for (top, values, color) in rows {
            let baseline = top + graphRowHeight - lineWidth / 2
            drawArea(values, x: x, base: baseline, sign: -1, height: graphRowHeight - lineWidth,
                     color: color, fill: 0.22, lineWidth: lineWidth)
        }
    }

    private static func drawStream(x: CGFloat, steps: [RatePoint], colors: GraphColors) {
        let center = height / 2
        let lineWidth: CGFloat = 1
        let amplitude = center - graphInset - lineWidth / 2
        drawArea(steps.map(\.sent), x: x, base: center, sign: -1, height: amplitude, color: colors.outgoing, fill: 0.28, lineWidth: lineWidth)
        drawArea(steps.map(\.received), x: x, base: center, sign: 1, height: amplitude, color: colors.incoming, fill: 0.28, lineWidth: lineWidth)
        let axis = NSBezierPath()
        axis.move(to: NSPoint(x: x, y: center))
        axis.line(to: NSPoint(x: x + graphWidth, y: center))
        stroke(axis, color: .labelColor, width: 1)
    }

    static func meterLevel(_ rate: Double) -> Int {
        guard rate > 0 else { return 0 }
        return meterThresholds.prefix { rate >= $0 }.count
    }

    private static func barLeft(_ x: CGFloat, slot: Int) -> CGFloat {
        x + CGFloat(slot) * barPitch + (barPitch - barWidth) / 2
    }

    private static func drawMeter(x: CGFloat, rate: RatePoint, colors: GraphColors) {
        let idle = NSColor.labelColor.withAlphaComponent(0.14)
        let rows = [(rate.sent, graphInset, colors.outgoing), (rate.received, rowHeight + centerGap / 2, colors.incoming)]
        for (value, y, color) in rows {
            let level = meterLevel(value)
            for i in meterThresholds.indices {
                let rect = NSRect(x: barLeft(x, slot: i), y: y, width: barWidth, height: graphRowHeight)
                (i < level ? color : idle).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            }
        }
    }

    // Steady traffic fills one third of the track. Leave room for a burst to stand out.
    static func activityLevels(_ steps: [RatePoint]) -> [CGFloat] {
        let totals = steps.map { $0.received + $0.sent }
        let sum = totals.reduce(0, +)
        guard sum > 0 else { return Array(repeating: 0, count: totals.count) }
        let ceiling = 3 * sum / Double(totals.count)
        return totals.map { CGFloat(min(1, $0 / ceiling)) }
    }

    private static func drawActivityBars(x: CGFloat, steps: [RatePoint], colors: GraphColors?) {
        let levels = activityLevels(steps)
        let trackHeight = height - 2 * graphInset
        let ink = NSColor.labelColor
        for i in 0..<stepCount {
            let left = x + CGFloat(i) * activityPitch
            var rect = NSRect(x: left, y: graphInset, width: activityPitch - 1, height: trackHeight)
            ink.withAlphaComponent(0.16).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
            let index = i - (stepCount - levels.count)
            guard index >= 0, levels[index] > 0 else { continue }
            rect.size.height = max(1, (levels[index] * trackHeight).rounded())
            rect.origin.y = height - graphInset - rect.height
            let bar = NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5)
            guard let colors else {
                ink.setFill()
                bar.fill()
                continue
            }
            let step = steps[index]
            let uploadShare = step.sent / (step.sent + step.received)
            NSGraphicsContext.saveGraphicsState()
            bar.addClip()
            colors.incoming.setFill()
            rect.fill()
            colors.outgoing.setFill()
            rect.size.height *= uploadShare
            rect.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private static func drawBars(x: CGFloat, steps: [RatePoint], colors: GraphColors) {
        let center = height / 2
        let up = scale(steps.map(\.sent), height: graphRowHeight), down = scale(steps.map(\.received), height: graphRowHeight)
        for (i, step) in steps.enumerated() {
            let left = barLeft(x, slot: slot(i, count: steps.count))
            let sent = up(step.sent), received = down(step.received)
            colors.outgoing.setFill()
            if sent > 0 { NSBezierPath(roundedRect: NSRect(x: left, y: center - centerGap / 2 - sent, width: barWidth, height: sent), xRadius: 1, yRadius: 1).fill() }
            colors.incoming.setFill()
            if received > 0 { NSBezierPath(roundedRect: NSRect(x: left, y: center + centerGap / 2, width: barWidth, height: received), xRadius: 1, yRadius: 1).fill() }
        }
    }

    private static func drawArea(_ values: [Double], x: CGFloat, base: CGFloat, sign: CGFloat, height: CGFloat,
                                 color: NSColor, fill: CGFloat, lineWidth: CGFloat) {
        guard !values.isEmpty else { return }
        let scale = scale(values, height: height)
        let points = values.enumerated().map { i, v in NSPoint(x: slotX(x, i, count: values.count), y: base + sign * scale(v)) }
        let edge = NSBezierPath()
        edge.move(to: points[0])
        points.dropFirst().forEach { edge.line(to: $0) }
        let area = NSBezierPath()
        area.append(edge)
        area.line(to: NSPoint(x: points[points.count - 1].x, y: base))
        area.line(to: NSPoint(x: points[0].x, y: base))
        area.close()
        color.withAlphaComponent(fill * color.alphaComponent).setFill()
        area.fill()
        stroke(edge, color: color, width: lineWidth)
    }

    private static let quietPeak: Double = 10_240

    private static func scale(_ values: [Double], height: CGFloat) -> (Double) -> CGFloat {
        let peak = max(quietPeak, values.max() ?? 0)
        return { height * CGFloat((max(0, $0) / peak).squareRoot()) }
    }

    static func steps(_ history: [RatePoint]) -> [RatePoint] {
        var steps: [RatePoint] = []
        steps.reserveCapacity(stepCount)
        var end = history.count
        while end > 0, steps.count < stepCount {
            let start = max(0, end - secondsPerStep)
            var peak = history[start]
            for point in history[(start + 1)..<end] {
                peak.received = max(peak.received, point.received)
                peak.sent = max(peak.sent, point.sent)
            }
            steps.append(peak)
            end = start
        }
        steps.reverse()
        return steps
    }

    private static func slot(_ i: Int, count: Int) -> Int { stepCount - count + i }

    private static func slotX(_ x: CGFloat, _ i: Int, count: Int) -> CGFloat {
        x + graphWidth * CGFloat(slot(i, count: count)) / CGFloat(stepCount - 1)
    }

    private static func stroke(_ path: NSBezierPath, color: NSColor, width: CGFloat) {
        path.lineWidth = width
        path.lineJoinStyle = .round
        color.setStroke()
        path.stroke()
    }

    private static func draw(_ text: String, font: NSFont, x: CGFloat, top: CGFloat) {
        let y = top + (rowHeight - (font.ascender - font.descender)) / 2
        (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: NSColor.labelColor])
    }

    private static func width(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private static func widest(_ texts: [String], font: NSFont) -> CGFloat {
        ceil(texts.map { width($0, font: font) }.max() ?? 0)
    }
}
