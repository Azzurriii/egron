import AppKit
import SwiftUI
import EgronCore

/// One second of whole system traffic, in bytes per second.
public struct RatePoint: Sendable, Hashable {
    public var received: Double
    public var sent: Double
}

/// The menu bar item while details are on: the graph of the last 30 seconds in the chosen shape, the upload and
/// download rates, and the filter mode symbol, each optional. While the filter is not active the graph's base or
/// center line is dashed and the mode symbol takes the menu bar text color; while protection is paused the whole item
/// is dimmed.
///
/// `MenuBarExtra` keeps a single image of its label, so the whole item is one image. Its drawing handler runs when
/// the menu bar draws it, so system colors resolve against the menu bar's own appearance. Every column has a fixed
/// width, so the item never changes size as the numbers change.
enum MenuBarSpeedImage {
    /// What the item shows. Rates are drawn whenever there is no graph, so the item always shows traffic.
    struct Layout: Hashable {
        var rates: Bool
        var graph: MenuBarGraphShape?
        var mode: Bool

        init(rates: Bool, graph: MenuBarGraphShape?, mode: Bool = false) {
            self.rates = rates || graph == nil
            self.graph = graph
            self.mode = mode
        }

        init(_ settings: AppSettings) {
            self.init(rates: settings.menuBarShowsRates, graph: settings.menuBarShowsGraph ? settings.menuBarGraphShape : nil,
                      mode: settings.menuBarShowsMode)
        }
    }

    /// Every shape draws ten steps, each the busiest second of three.
    private static let stepCount = 10
    private static let secondsPerStep = 3
    static let historyLength = stepCount * secondsPerStep

    private static let height: CGFloat = 22
    private static let rowHeight: CGFloat = 11
    private static let graphWidth: CGFloat = 56
    private static let symbolWidth: CGFloat = 16
    private static let gap: CGFloat = 4
    private static let halfHeight = height / 2 - 2
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    private static let unitFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private static let valueWidth = widest(["999", "99.9"], font: valueFont)
    private static let unitWidth = widest(["B/s", "KB/s", "MB/s", "GB/s", "TB/s", "PB/s"], font: unitFont)
    private static var ratesWidth: CGFloat { valueWidth + 2 + unitWidth }

    /// Left edges of the shown columns, left to right: graph, rates, mode symbol.
    private static func columns(_ layout: Layout) -> (graph: CGFloat?, rates: CGFloat?, mode: CGFloat?, width: CGFloat) {
        var x: CGFloat = 0
        func place(_ shown: Bool, _ width: CGFloat) -> CGFloat? {
            guard shown else { return nil }
            if x > 0 { x += gap }
            defer { x += width }
            return x
        }
        let graph = place(layout.graph != nil, graphWidth)
        let rates = place(layout.rates, ratesWidth)
        let mode = place(layout.mode, symbolWidth)
        return (graph, rates, mode, x)
    }

    /// The image's width for a layout, which no rate, status, mode or history changes.
    static func width(_ layout: Layout) -> CGFloat { columns(layout).width }

    static func image(history: [RatePoint], received: Double, sent: Double, layout: Layout, mode: OperatingMode,
                      status: FilterStatus, paused: Bool) -> NSImage {
        let columns = columns(layout)
        let filtering = status.isFiltering
        let image = NSImage(size: NSSize(width: columns.width, height: height), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            if paused { ctx.setAlpha(0.4) }
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            if let x = columns.graph, let shape = layout.graph {
                let steps = steps(history)
                switch shape {
                case .lines: drawLines(x: x, steps: steps, filtering: filtering)
                case .stream: drawStream(x: x, steps: steps, filtering: filtering)
                case .bars: drawBars(x: x, steps: steps, filtering: filtering)
                }
            }
            if let x = columns.rates {
                drawRate(x: x, top: 0, rate: sent)
                drawRate(x: x, top: rowHeight, rate: received)
            }
            if let x = columns.mode { drawSymbol(mode, x: x, filtering: filtering) }
            ctx.endTransparencyLayer()
            return true
        }
        image.accessibilityDescription = accessibilityText(received: received, sent: sent, mode: layout.mode ? mode : nil,
                                                           status: status, paused: paused)
        return image
    }

    static func accessibilityText(received: Double, sent: Double, mode: OperatingMode?, status: FilterStatus, paused: Bool) -> String {
        let parts = ["Egron", mode?.title, paused ? "Protection paused" : status.text,
                     "upload \(Formatting.rate(sent))", "download \(Formatting.rate(received))"]
        return parts.compactMap { $0 }.joined(separator: ", ")
    }

    private static var outgoing: NSColor { NSColor(Theme.outgoing) }
    private static var incoming: NSColor { NSColor(Theme.incoming) }

    // MARK: Rates and mode

    private static func drawRate(x: CGFloat, top: CGFloat, rate: Double) {
        let parts = Formatting.rateParts(rate)
        draw(parts.value, font: valueFont, x: x + valueWidth - width(parts.value, font: valueFont), top: top)
        draw(parts.unit, font: unitFont, x: x + valueWidth + 2, top: top)
    }

    /// The filter mode symbol in its color, or in the menu bar text color while the filter is not active.
    private static func drawSymbol(_ mode: OperatingMode, x: CGFloat, filtering: Bool) {
        let color = filtering ? NSColor(mode.tint) : .labelColor
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let symbol = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        symbol.draw(in: NSRect(x: x + (symbolWidth - symbol.size.width) / 2, y: (height - symbol.size.height) / 2,
                               width: symbol.size.width, height: symbol.size.height))
    }

    // MARK: Graph shapes

    /// Upload over download, each its own row: a trace with a light fill under it. The row's baseline is drawn,
    /// dashed, only while the filter is not active.
    private static func drawLines(x: CGFloat, steps: [RatePoint], filtering: Bool) {
        for (top, values, color) in [(CGFloat(0), steps.map(\.sent), outgoing), (rowHeight, steps.map(\.received), incoming)] {
            let baseline = top + rowHeight - 0.75
            if !filtering { line(x: x, y: baseline, width: 0.6, alpha: 0.6, dashed: true) }
            drawArea(values, x: x, base: baseline, sign: -1, height: 9, color: color, fill: 0.22, lineWidth: 1.2)
        }
    }

    /// Upload above the center line and download below it as filled areas, each scaled to its own peak, so a small
    /// upload keeps its shape next to a large download.
    private static func drawStream(x: CGFloat, steps: [RatePoint], filtering: Bool) {
        let center = height / 2
        drawArea(steps.map(\.sent), x: x, base: center, sign: -1, height: halfHeight, color: outgoing, fill: 0.28, lineWidth: 1)
        drawArea(steps.map(\.received), x: x, base: center, sign: 1, height: halfHeight, color: incoming, fill: 0.28, lineWidth: 1)
        line(x: x, y: center, width: 1, alpha: 1, dashed: !filtering)
    }

    /// Upload above the center line and download below it as columns, one per step, each direction scaled to its
    /// own peak.
    private static func drawBars(x: CGFloat, steps: [RatePoint], filtering: Bool) {
        let center = height / 2
        let up = scale(steps.map(\.sent), height: halfHeight), down = scale(steps.map(\.received), height: halfHeight)
        let pitch = graphWidth / CGFloat(stepCount)
        let barWidth = (pitch * 0.7).rounded()
        let outgoing = outgoing, incoming = incoming
        for (i, step) in steps.enumerated() {
            let left = x + CGFloat(slot(i, count: steps.count)) * pitch + (pitch - barWidth) / 2
            let sent = up(step.sent), received = down(step.received)
            outgoing.setFill()
            if sent > 0 { NSBezierPath(roundedRect: NSRect(x: left, y: center - 0.6 - sent, width: barWidth, height: sent), xRadius: 1, yRadius: 1).fill() }
            incoming.setFill()
            if received > 0 { NSBezierPath(roundedRect: NSRect(x: left, y: center + 0.6, width: barWidth, height: received), xRadius: 1, yRadius: 1).fill() }
        }
        if !filtering { line(x: x, y: center, width: 0.8, alpha: 1, dashed: true) }
    }

    /// The steps as an area from `base` (upward when `sign` is -1), lightly filled, with its edge stroked.
    private static func drawArea(_ values: [Double], x: CGFloat, base: CGFloat, sign: CGFloat, height: CGFloat,
                                 color: NSColor, fill: CGFloat, lineWidth: CGFloat) {
        guard !values.isEmpty else { return }
        let scale = scale(values, height: height)
        let points = values.enumerated().map { i, v in NSPoint(x: slotX(x, i, count: values.count), y: base + sign * scale(v)) }
        let edge = NSBezierPath()
        edge.move(to: points[0])
        points.dropFirst().forEach { edge.line(to: $0) }
        let area = edge.copy() as! NSBezierPath
        area.line(to: NSPoint(x: points[points.count - 1].x, y: base))
        area.line(to: NSPoint(x: points[0].x, y: base))
        area.close()
        color.withAlphaComponent(fill).setFill()
        area.fill()
        stroke(edge, color: color, width: lineWidth)
    }

    /// Below this peak a direction counts as idle, so background chatter of a few hundred bytes a second stays near the baseline.
    private static let quietPeak: Double = 10_240

    /// Height for a rate: the square root of its share of the peak of its own direction (at least `quietPeak`).
    /// The square root keeps steady small traffic visible next to a burst, which a straight share flattens.
    private static func scale(_ values: [Double], height: CGFloat) -> (Double) -> CGFloat {
        let peak = max(quietPeak, values.max() ?? 0)
        return { height * CGFloat((max(0, $0) / peak).squareRoot()) }
    }

    /// The history in steps of `secondsPerStep`, oldest first, counted back from the newest second so the last step
    /// is always complete: each step holds the highest rate of its seconds in each direction.
    private static func steps(_ history: [RatePoint]) -> [RatePoint] {
        var steps: [RatePoint] = []
        var end = history.count
        while end > 0, steps.count < stepCount {
            let slice = history[max(0, end - secondsPerStep) ..< end]
            steps.append(RatePoint(received: slice.map(\.received).max() ?? 0, sent: slice.map(\.sent).max() ?? 0))
            end -= secondsPerStep
        }
        return steps.reversed()
    }

    /// The slot of step `i` of `count`, right aligned so the newest step is always in the last slot.
    private static func slot(_ i: Int, count: Int) -> Int { stepCount - count + i }

    private static func slotX(_ x: CGFloat, _ i: Int, count: Int) -> CGFloat {
        x + graphWidth * CGFloat(slot(i, count: count)) / CGFloat(stepCount - 1)
    }

    /// A line across the graph: its center line, or a row's baseline.
    private static func line(x: CGFloat, y: CGFloat, width: CGFloat, alpha: CGFloat, dashed: Bool) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x, y: y))
        path.line(to: NSPoint(x: x + graphWidth, y: y))
        if dashed { path.setLineDash([2, 1.6], count: 2, phase: 0) }
        stroke(path, color: NSColor.labelColor.withAlphaComponent(alpha), width: width)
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
