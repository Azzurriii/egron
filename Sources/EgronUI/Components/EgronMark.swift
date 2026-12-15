import SwiftUI
import AppKit

/// The Egron mark as a `Shape` of its centre lines. Stroke it with `lineWidth = 20 * (height / 90)` or use
/// `EgronMarkView`.
nonisolated public struct EgronMark: Shape {
    public static let viewBox = CGRect(x: 0, y: 15, width: 120, height: 90)
    public static let strokeWidth: CGFloat = 20

    /// When false the path stops where the strands meet, without the egress line to the right (see `egressPath`).
    public var includesEgress: Bool

    public init(includesEgress: Bool = true) { self.includesEgress = includesEgress }

    public func path(in rect: CGRect) -> Path {
        let p = Self.point(in: rect)
        var path = Path()
        path.move(to: p(4, 61)); path.addLine(to: p(78, 61))
        path.move(to: p(4, 30)); path.addLine(to: p(22, 30))
        path.addCurve(to: p(76, 61), control1: p(49, 30), control2: p(49, 61))
        path.move(to: p(4, 92)); path.addLine(to: p(24, 92))
        path.addCurve(to: p(78, 61), control1: p(51, 92), control2: p(51, 61))
        if includesEgress { path.addLine(to: p(114, 61)) }
        return path
    }

    /// The egress line alone: where the strands leave to the right.
    public func egressPath(in rect: CGRect) -> Path {
        let p = Self.point(in: rect)
        var path = Path()
        path.move(to: p(78, 61)); path.addLine(to: p(114, 61))
        return path
    }

    private static func point(in rect: CGRect) -> (CGFloat, CGFloat) -> CGPoint {
        let vb = viewBox
        let s = min(rect.width / vb.width, rect.height / vb.height)
        let ox = rect.minX + (rect.width - vb.width * s) / 2
        let oy = rect.minY + (rect.height - vb.height * s) / 2
        return { x, y in CGPoint(x: ox + (x - vb.minX) * s, y: oy + (y - vb.minY) * s) }
    }
}

public struct EgronMarkView<S: ShapeStyle>: View {
    let height: CGFloat
    let style: S

    public init(height: CGFloat = 22, style: S) { self.height = height; self.style = style }

    public var body: some View {
        EgronMark()
            .stroke(style, style: StrokeStyle(lineWidth: EgronMark.strokeWidth * height / EgronMark.viewBox.height, lineCap: .butt, lineJoin: .round))
            .frame(width: height * EgronMark.viewBox.width / EgronMark.viewBox.height, height: height)
            .accessibilityHidden(true)
    }
}

public extension EgronMarkView where S == HierarchicalShapeStyle {
    init(height: CGFloat = 22) { self.init(height: height, style: .primary) }
}

public extension EgronMark {
    @MainActor static func menuBarImage(height: CGFloat = 16) -> NSImage {
        let width = height * viewBox.width / viewBox.height
        let image = NSImage(size: NSSize(width: width, height: height), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(strokeWidth * height / viewBox.height)
            ctx.setLineJoin(.round)
            ctx.addPath(EgronMark().path(in: rect).cgPath)
            ctx.strokePath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Egron"
        return image
    }
}

/// The app icon from the bundle (the brand kit's tile), for headers such as About and the Pro sheet.
struct EgronAppIcon: View {
    var size: CGFloat = 56

    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
