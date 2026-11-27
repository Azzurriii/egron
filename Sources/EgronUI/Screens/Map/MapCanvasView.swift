import SwiftUI
import EgronCore

/// The world map: land from `WorldMap`, tinted countries, pins, optional arcs from "You" (this Mac).
///
/// The projected land paths are built once per world map (`MapGeometryCache`); zooming and panning only change the
/// transform the canvas applies, so nothing is re-projected per frame. Pan, zoom and hover state lives here, so
/// moving the pointer never recomputes the connection aggregates in the parent.
struct MapCanvasView: View {
    let geometry: MapGeometry
    let aggregate: MapAggregate
    /// Base-space position of "You" (this Mac), or nil when unknown (no marker, no arcs).
    let home: CGPoint?
    let showLines: Bool
    let selectedCode: String?
    let onSelect: (String?) -> Void

    @State private var viewport = MapViewport()
    @State private var dragStart: MapViewport?
    @State private var pinchStart: MapViewport?
    @State private var isDragging = false
    @State private var hover: MapHit?
    @State private var hoverPoint: CGPoint = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Derived once per body, shared by drawing, hit-testing and accessibility.
    private var marks: [MapPinMark] { aggregate.marks() }
    private var statsByCode: [String: CountryStat] { Dictionary(aggregate.countries.map { ($0.countryCode, $0) }, uniquingKeysWith: { a, _ in a }) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let marks = marks
            let stats = statsByCode
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    canvas(size: size, marks: marks, stats: stats)
                    MapScrollCatcher { handleScroll($0, in: size) }
                        .allowsHitTesting(false)
                    tooltip(in: size, marks: marks)
                }
                .contentShape(Rectangle())
                .gesture(pan(in: size))
                .simultaneousGesture(zoomGesture(in: size))
                .simultaneousGesture(SpatialTapGesture().onEnded { select(at: $0.location, in: size, marks: marks) })
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p):
                        hoverPoint = p
                        let h = MapHitTesting.hit(at: p, in: size, viewport: viewport, pins: marks, geometry: geometry,
                                                  maximumConnections: aggregate.maxPinConnections)
                        if h != hover { hover = h }
                    case .ended:
                        hover = nil
                    }
                }
                .pointerStyle(isDragging ? .grabActive : (hover == nil ? .grabIdle : .link))
                .focusable()
                .focusEffectDisabled()
                .onKeyPress(phases: [.down, .repeat]) { handleKey($0, in: size) }
                .accessibilityRepresentation { accessibleList }

                controls(in: size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(10)
            }
            .onChange(of: selectedCode) { _, code in
                guard let code, let label = geometry.country(code: code)?.labelPoint else { return }
                let revealed = viewport.revealing(label, in: size)
                if reduceMotion { viewport = revealed } else { withAnimation(.smooth(duration: 0.35)) { viewport = revealed } }
            }
            .onChange(of: size) { _, new in viewport = viewport.clamped(in: new) }
        }
        .background(Theme.cardBackground.overlay(Color.blue.opacity(0.04)))
    }

    // MARK: Drawing

    private func canvas(size: CGSize, marks: [MapPinMark], stats: [String: CountryStat]) -> some View {
        Canvas(rendersAsynchronously: false) { context, canvasSize in
            let vp = viewport.clamped(in: canvasSize)
            let scale = vp.scale(in: canvasSize)
            guard scale > 0 else { return }

            // Land, borders, tinted and selected countries share one transform; line widths are divided by the scale
            // so they stay hairlines at any zoom.
            var world = context
            world.concatenate(vp.transform(in: canvasSize))
            world.fill(geometry.landPath, with: .color(.primary.opacity(0.10)))
            let maxVolume = max(aggregate.maxCountryConnections, 1)
            for (code, stat) in stats {
                guard let country = geometry.country(code: code) else { continue }
                let intensity = 0.18 + 0.42 * (Double(stat.connections) / Double(maxVolume)).squareRoot()
                let base: Color = stat.denied >= stat.connections ? Theme.denied : Theme.accent
                world.fill(country.path, with: .color(base.opacity(intensity)))
            }
            world.stroke(geometry.landPath, with: .color(.primary.opacity(0.28)), style: StrokeStyle(lineWidth: 0.5 / scale, lineJoin: .round))
            if case .country(let hovered) = hover, hovered != selectedCode, let g = geometry.country(code: hovered) {
                world.fill(g.path, with: .color(.primary.opacity(0.10)))
            }
            if let selectedCode, let g = geometry.country(code: selectedCode) {
                world.fill(g.path, with: .color(Theme.accent.opacity(0.45)))
                world.stroke(g.path, with: .color(Theme.accent), style: StrokeStyle(lineWidth: 1.6 / scale, lineJoin: .round))
            }

            // Arcs from "You" to every pin, the selected country's emphasised.
            let homeScreen = home.map { vp.toScreen($0, in: canvasSize) }
            if showLines, let homeScreen {
                for emphasised in [false, true] {
                    for mark in marks where (mark.countryCode == selectedCode) == emphasised {
                        let end = vp.toScreen(mark.base, in: canvasSize)
                        guard hypot(end.x - homeScreen.x, end.y - homeScreen.y) > 2 else { continue }
                        var arc = Path()
                        arc.move(to: homeScreen)
                        arc.addQuadCurve(to: end, control: MapArc.control(from: homeScreen, to: end))
                        let colour: Color = mark.isDenied ? Theme.denied : Theme.accent
                        let style = StrokeStyle(lineWidth: emphasised ? 2.4 : 1.2, lineCap: .round,
                                                dash: mark.isDenied ? (emphasised ? [5, 4] : [3, 3]) : [])
                        context.stroke(arc, with: .color(colour.opacity(emphasised ? 0.95 : (mark.isDenied ? 0.5 : 0.32))), style: style)
                    }
                }
            }

            // Pins, largest first so small ones stay on top.
            let maxPin = aggregate.maxPinConnections
            let visible = CGRect(origin: .zero, size: canvasSize).insetBy(dx: -30, dy: -30)
            for mark in marks {
                let c = vp.toScreen(mark.base, in: canvasSize)
                guard visible.contains(c) else { continue }
                let d = MapPinMark.diameter(connections: mark.connections, maximum: maxPin)
                let rect = CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
                let isSelected = mark.countryCode == selectedCode
                let isHovered = hover == .pin(id: mark.id, countryCode: mark.countryCode)
                if isSelected || isHovered {
                    context.stroke(Path(ellipseIn: rect.insetBy(dx: -4, dy: -4)), with: .color(.primary.opacity(isSelected ? 0.9 : 0.5)), lineWidth: 2)
                }
                context.fill(Path(ellipseIn: rect), with: .color(mark.isDenied ? Theme.denied : Theme.accent))
                context.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.9)), lineWidth: 1.5)
                if d >= 22 {
                    let text = context.resolve(Text(MapPinMark.label(for: mark.connections)).font(.system(size: 10, weight: .bold)).monospacedDigit().foregroundStyle(.white))
                    context.draw(text, at: c, anchor: .center)
                }
            }

            // "You" (this Mac).
            if let homeScreen, CGRect(origin: .zero, size: canvasSize).insetBy(dx: -60, dy: -30).contains(homeScreen) {
                let dot = CGRect(x: homeScreen.x - 6, y: homeScreen.y - 6, width: 12, height: 12)
                context.fill(Path(ellipseIn: dot), with: .color(.primary))
                context.stroke(Path(ellipseIn: dot), with: .color(Color(nsColor: .windowBackgroundColor)), lineWidth: 2.5)
                let label = context.resolve(Text("You").font(.system(size: 11, weight: .bold)).foregroundStyle(Color(nsColor: .windowBackgroundColor)))
                let measured = label.measure(in: CGSize(width: 200, height: 40))
                let pill = CGRect(x: homeScreen.x + 10, y: homeScreen.y - measured.height / 2 - 2, width: measured.width + 12, height: measured.height + 4)
                context.fill(Path(roundedRect: pill, cornerRadius: 6), with: .color(.primary))
                context.draw(label, at: CGPoint(x: pill.minX + 6, y: pill.midY), anchor: .leading)
            }
        }
    }

    // MARK: Tooltip

    @ViewBuilder private func tooltip(in size: CGSize, marks: [MapPinMark]) -> some View {
        if !isDragging, let hover, let content = tooltipContent(for: hover) {
            VStack(alignment: .leading, spacing: 2) {
                Text(content.title).font(.callout.weight(.semibold))
                ForEach(content.lines, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).tabularNumbers() }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
            .fixedSize()
            .offset(x: min(hoverPoint.x + 14, max(size.width - 230, 0)), y: max(hoverPoint.y - 56, 4))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private struct TooltipContent { var title: String; var lines: [String] }

    private func tooltipContent(for hit: MapHit) -> TooltipContent? {
        func lines(connections: Int, denied: Int, bytes: UInt64) -> [String] {
            var out = ["\(Formatting.count(connections)) \(connections == 1 ? "connection" : "connections")"]
            if denied > 0 { out.append("\(Formatting.count(denied)) denied") }
            out.append("Data \(Formatting.bytes(bytes))")
            return out
        }
        switch hit {
        case .pin(let id, _):
            guard let pin = aggregate.pins.first(where: { $0.id == id }) else { return nil }
            let bytes = aggregate.pinBytes[id] ?? 0
            if pin.city.isEmpty { return TooltipContent(title: pin.country, lines: lines(connections: pin.connections, denied: pin.denied, bytes: bytes)) }
            return TooltipContent(title: "\(pin.city), \(pin.country)", lines: lines(connections: pin.connections, denied: pin.denied, bytes: bytes))
        case .country(let code):
            let name = geometry.country(code: code)?.name ?? code
            guard let stat = aggregate.stat(for: code) else { return TooltipContent(title: name, lines: ["No connections"]) }
            return TooltipContent(title: stat.country, lines: lines(connections: stat.connections, denied: stat.denied, bytes: stat.bytes))
        }
    }

    // MARK: Gestures

    private func pan(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                if dragStart == nil { dragStart = viewport; isDragging = true }
                if let start = dragStart { viewport = start.panned(by: value.translation, in: size) }
            }
            .onEnded { _ in dragStart = nil; isDragging = false }
    }

    private func zoomGesture(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchStart == nil { pinchStart = viewport }
                if let start = pinchStart { viewport = start.zoomed(by: value.magnification, about: value.startLocation, in: size) }
            }
            .onEnded { _ in pinchStart = nil }
    }

    private func select(at point: CGPoint, in size: CGSize, marks: [MapPinMark]) {
        let hit = MapHitTesting.hit(at: point, in: size, viewport: viewport, pins: marks, geometry: geometry,
                                    maximumConnections: aggregate.maxPinConnections)
        onSelect(hit?.countryCode)
    }

    private func handleScroll(_ event: MapScrollEvent, in size: CGSize) -> Bool {
        if event.isPrecise && !event.commandHeld {
            viewport = viewport.panned(by: event.delta, in: size)
        } else {
            let factor = exp(event.delta.height * (event.isPrecise ? 0.01 : 0.12))
            viewport = viewport.zoomed(by: factor, about: event.location, in: size)
        }
        return true
    }

    private func handleKey(_ press: KeyPress, in size: CGSize) -> KeyPress.Result {
        let step: CGFloat = 40
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        switch press.key {
        case .leftArrow: viewport = viewport.panned(by: CGSize(width: step, height: 0), in: size)
        case .rightArrow: viewport = viewport.panned(by: CGSize(width: -step, height: 0), in: size)
        case .upArrow: viewport = viewport.panned(by: CGSize(width: 0, height: step), in: size)
        case .downArrow: viewport = viewport.panned(by: CGSize(width: 0, height: -step), in: size)
        default:
            switch press.characters {
            case "+", "=": viewport = viewport.zoomed(by: 1.5, about: centre, in: size)
            case "-", "_": viewport = viewport.zoomed(by: 1 / 1.5, about: centre, in: size)
            case "0": resetView()
            default: return .ignored
            }
        }
        return .handled
    }

    private func resetView() {
        if reduceMotion { viewport = MapViewport() } else { withAnimation(.smooth(duration: 0.3)) { viewport = MapViewport() } }
    }

    // MARK: Controls

    private func controls(in size: CGSize) -> some View {
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        return VStack(spacing: 0) {
            controlButton("Zoom In", systemImage: "plus", disabled: viewport.zoom >= MapViewport.maxZoom) {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { viewport = viewport.zoomed(by: 1.6, about: centre, in: size) }
            }
            Divider().frame(width: 28)
            controlButton("Zoom Out", systemImage: "minus", disabled: viewport.zoom <= MapViewport.minZoom) {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { viewport = viewport.zoomed(by: 1 / 1.6, about: centre, in: size) }
            }
            Divider().frame(width: 28)
            controlButton("Reset View", systemImage: "arrow.counterclockwise", disabled: viewport == MapViewport()) { resetView() }
        }
        .floatingGlass(cornerRadius: 10)
    }

    private func controlButton(_ title: String, systemImage: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: 12, weight: .semibold)).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(title)
        .accessibilityLabel(title)
    }

    // MARK: Accessibility

    /// VoiceOver sees the map as a list of countries with traffic, in the same order as the side panel.
    private var accessibleList: some View {
        List(aggregate.countries) { stat in
            Button { onSelect(stat.countryCode) } label: {
                Text("\(stat.country), \(Formatting.count(stat.connections)) \(stat.connections == 1 ? "connection" : "connections")"
                     + (stat.denied > 0 ? ", \(Formatting.count(stat.denied)) denied" : "") + ", \(Formatting.bytes(stat.bytes))")
            }
            .accessibilityAddTraits(stat.countryCode == selectedCode ? .isSelected : [])
        }
        .accessibilityLabel("Connection map")
    }
}
