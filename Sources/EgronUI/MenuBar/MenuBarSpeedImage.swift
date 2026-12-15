import AppKit
import SwiftUI
import EgronCore

/// One second of whole system traffic, in bytes per second.
public struct RatePoint: Sendable, Hashable {
    public var received: Double
    public var sent: Double
}

/// The menu bar item while details are on: the upload and download rates, the graph of the last 30 seconds in the
/// chosen shape, or both. While the filter is not active the graph's center line and the rates' color keys are
/// dashed; while protection is paused the whole item is dimmed.
///
/// `MenuBarExtra` keeps a single image of its label, so the whole item is one image. Its drawing handler runs when
/// the menu bar draws it, so system colors resolve against the menu bar's own appearance. Every column has a fixed
/// width, so the item never changes size as the numbers change.
enum MenuBarSpeedImage {
    /// What the item shows. Rates are drawn whenever there is no graph, so the item is never empty.
    struct Layout: Hashable {
        var rates: Bool
        var graph: MenuBarGraphShape?

        init(rates: Bool, graph: MenuBarGraphShape?) {
            self.rates = rates || graph == nil
            self.graph = graph
        }

        init(_ settings: AppSettings) {
            self.init(rates: settings.menuBarShowsRates, graph: settings.menuBarShowsGraph ? settings.menuBarGraphShape : nil)
        }
    }

    static let historyLength = 30

    private static let height: CGFloat = 22
    private static let rowHeight: CGFloat = 11
    private static let keyWidth: CGFloat = 2
    private static let graphWidth: CGFloat = 36
    private static let gap: CGFloat = 6
    private static let barCount = 15
    private static let dash: [CGFloat] = [2, 1.6]
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
    private static let unitFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
    private static let valueWidth = widest(["999", "99.9"], font: valueFont)
    private static let unitWidth = widest(["B/s", "KB/s", "MB/s", "GB/s", "TB/s", "PB/s"], font: unitFont)
    private static var ratesWidth: CGFloat { keyWidth + 3 + valueWidth + 2 + unitWidth }

    /// The image's width for a layout, which no rate, status or history changes.
    static func width(_ layout: Layout) -> CGFloat {
        let rates = layout.rates ? ratesWidth : 0
        guard layout.graph != nil else { return rates }
        return rates + (layout.rates ? gap : 0) + graphWidth
    }

    static func image(history: [RatePoint], received: Double, sent: Double, layout: Layout, status: FilterStatus, paused: Bool) -> NSImage {
        let size = NSSize(width: width(layout), height: height)
        let filtering = status.isFiltering
        let image = NSImage(size: size, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            if paused { ctx.setAlpha(0.4) }
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            if layout.rates {
                drawRate(top: 0, rate: sent, color: outgoing, filtering: filtering)
                drawRate(top: rowHeight, rate: received, color: incoming, filtering: filtering)
            }
            if let shape = layout.graph {
                let x = size.width - graphWidth
                switch shape {
                case .lines: drawLines(x: x, history: history, filtering: filtering)
                case .stream: drawStream(x: x, history: history, filtering: filtering)
                case .bars: drawBars(x: x, history: history, filtering: filtering)
                }
            }
            ctx.endTransparencyLayer()
            return true
        }
        image.accessibilityDescription = accessibilityText(received: received, sent: sent, status: status, paused: paused)
        return image
    }

    static func accessibilityText(received: Double, sent: Double, status: FilterStatus, paused: Bool) -> String {
        "Egron, \(paused ? "Protection paused" : status.text), upload \(Formatting.rate(sent)), download \(Formatting.rate(received))"
    }

    private static var outgoing: NSColor { NSColor(Theme.outgoing) }
    private static var incoming: NSColor { NSColor(Theme.incoming) }

    // MARK: Rates

    /// One row: the color key, then the rate. The key is dashed while the filter is not active, so the status shows
    /// even with no graph.
    private static func drawRate(top: CGFloat, rate: Double, color: NSColor, filtering: Bool) {
        color.setFill()
        if filtering {
            NSBezierPath(roundedRect: NSRect(x: 0, y: top + 2, width: keyWidth, height: rowHeight - 4), xRadius: 1, yRadius: 1).fill()
        } else {
            for piece in 0..<3 { NSRect(x: 0, y: top + 2 + CGFloat(piece) * 2.5, width: keyWidth, height: 1.5).fill() }
        }
        let parts = Formatting.rateParts(rate)
        let valueX = keyWidth + 3
        draw(parts.value, font: valueFont, color: .labelColor, x: valueX + valueWidth - width(parts.value, font: valueFont), top: top)
        draw(parts.unit, font: unitFont, color: .secondaryLabelColor, x: valueX + valueWidth + 2, top: top)
    }

    // MARK: Graph shapes

    /// Upload over download, each scaled to its own peak, above a faint baseline.
    private static func drawLines(x: CGFloat, history: [RatePoint], filtering: Bool) {
        let traceHeight: CGFloat = 7
        for (top, values, color) in [(CGFloat(0), history.map(\.sent), outgoing), (rowHeight, history.map(\.received), incoming)] {
            let baseline = top + (rowHeight + traceHeight) / 2
            centerLine(x: x, y: baseline, width: 0.5, alpha: 0.35, filtering: filtering)
            let peak = max(1, values.max() ?? 0)
            let path = NSBezierPath()
            for (i, value) in values.enumerated() {
                let point = NSPoint(x: slotX(x, i, count: values.count), y: baseline - traceHeight * CGFloat(max(0, value) / peak))
                if i == 0 { path.move(to: point) } else { path.line(to: point) }
            }
            stroke(path, color: color, width: 1.2)
        }
    }

    /// Upload above the center line and download below it as filled areas, each scaled to its own peak like Lines,
    /// so a small upload keeps its shape next to a large download.
    private static func drawStream(x: CGFloat, history: [RatePoint], filtering: Bool) {
        let center = height / 2
        for (values, sign, color) in [(history.map(\.sent), CGFloat(-1), outgoing), (history.map(\.received), CGFloat(1), incoming)] where !values.isEmpty {
            let scale = halfHeightScale(values)
            let points = values.enumerated().map { i, v in NSPoint(x: slotX(x, i, count: values.count), y: center + sign * scale(v)) }
            let area = NSBezierPath()
            area.move(to: NSPoint(x: points[0].x, y: center))
            points.forEach { area.line(to: $0) }
            area.line(to: NSPoint(x: points[points.count - 1].x, y: center))
            area.close()
            color.withAlphaComponent(0.28).setFill()
            area.fill()
            let edge = NSBezierPath()
            edge.move(to: points[0])
            points.dropFirst().forEach { edge.line(to: $0) }
            stroke(edge, color: color, width: 1)
        }
        centerLine(x: x, y: center, width: 1, alpha: 1, filtering: filtering)
    }

    /// Upload above the center line and download below it as columns, one for every two seconds (the higher one),
    /// each direction scaled to its own peak.
    private static func drawBars(x: CGFloat, history: [RatePoint], filtering: Bool) {
        let center = height / 2
        let up = halfHeightScale(history.map(\.sent)), down = halfHeightScale(history.map(\.received))
        let padded = Array(repeating: RatePoint(received: 0, sent: 0), count: max(0, historyLength - history.count)) + history.suffix(historyLength)
        let pitch = graphWidth / CGFloat(barCount)
        for bar in 0..<barCount {
            let pair = padded[bar * 2 ..< bar * 2 + 2]
            let left = x + CGFloat(bar) * pitch + (pitch - 1.6) / 2
            let sent = up(pair.map(\.sent).max() ?? 0), received = down(pair.map(\.received).max() ?? 0)
            outgoing.setFill()
            if sent > 0 { NSBezierPath(roundedRect: NSRect(x: left, y: center - 0.6 - sent, width: 1.6, height: sent), xRadius: 0.5, yRadius: 0.5).fill() }
            incoming.setFill()
            if received > 0 { NSBezierPath(roundedRect: NSRect(x: left, y: center + 0.6, width: 1.6, height: received), xRadius: 0.5, yRadius: 0.5).fill() }
        }
        if !filtering { centerLine(x: x, y: center, width: 0.8, alpha: 1, filtering: false) }
    }

    /// Height above or below the center line for a rate: its share of the peak of its own direction.
    private static func halfHeightScale(_ values: [Double]) -> (Double) -> CGFloat {
        let peak = max(1, values.max() ?? 0)
        let half = height / 2 - 2
        return { half * CGFloat(max(0, $0) / peak) }
    }

    /// The x of history entry `i` of `count`, right aligned so the newest second is always at the right edge.
    private static func slotX(_ x: CGFloat, _ i: Int, count: Int) -> CGFloat {
        x + graphWidth * CGFloat(historyLength - count + i) / CGFloat(historyLength - 1)
    }

    /// The graph's center or base line: solid while filtering, dashed while the filter is not active.
    private static func centerLine(x: CGFloat, y: CGFloat, width: CGFloat, alpha: CGFloat, filtering: Bool) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: x, y: y))
        path.line(to: NSPoint(x: x + graphWidth, y: y))
        if !filtering { path.setLineDash(dash, count: dash.count, phase: 0) }
        stroke(path, color: NSColor.labelColor.withAlphaComponent(alpha), width: width)
    }

    private static func stroke(_ path: NSBezierPath, color: NSColor, width: CGFloat) {
        path.lineWidth = width
        path.lineJoinStyle = .round
        color.setStroke()
        path.stroke()
    }

    private static func draw(_ text: String, font: NSFont, color: NSColor, x: CGFloat, top: CGFloat) {
        let y = top + (rowHeight - (font.ascender - font.descender)) / 2
        (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color])
    }

    private static func width(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private static func widest(_ texts: [String], font: NSFont) -> CGFloat {
        ceil(texts.map { width($0, font: font) }.max() ?? 0)
    }
}
