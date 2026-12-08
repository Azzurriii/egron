import SwiftUI
import EgronCore

/// Land paths are projected once per world map (`MapGeometryCache`); zoom and pan only change the canvas transform.
/// Places that would overlap are drawn as one marker (`MapClustering`) and split apart as the user zooms in.
struct MapCanvasView: View {
    let geometry: MapGeometry
    /// Finer outlines used from `detailZoom` on, or nil while they load (or when they are missing).
    let detail: MapGeometry?
    let aggregate: MapAggregate
    /// Base-space position of "You" (this Mac), or nil when unknown (no marker, no arcs).
    let home: CGPoint?
    let showLines: Bool
    let selection: MapSelection
    let onSelect: (MapSelection) -> Void
    /// Right-click items that move "You"; nil leaves the map without a context menu.
    let homeMenu: MapHomeMenu?

    static let detailZoom: CGFloat = 3
    /// City names are drawn from this zoom on, where they no longer crowd the world view.
    static let labelZoom: CGFloat = 2.5

    @State private var viewport: MapViewport
    @State private var dragStart: MapViewport?
    @State private var pinchStart: MapViewport?
    @State private var isDragging = false
    @State private var hover: MapHit?
    @State private var pointer = MapPointer()
    @State private var layoutCache = MapLayoutCache()
    /// The last selection made by clicking the map, which is already in view and must not move it.
    @State private var tapped: MapSelection?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(geometry: MapGeometry, detail: MapGeometry?, aggregate: MapAggregate, home: CGPoint?, showLines: Bool,
         selection: MapSelection, initialViewport: MapViewport = MapViewport(), homeMenu: MapHomeMenu? = nil,
         onSelect: @escaping (MapSelection) -> Void) {
        self.geometry = geometry; self.detail = detail; self.aggregate = aggregate; self.home = home
        self.showLines = showLines; self.selection = selection; self.homeMenu = homeMenu; self.onSelect = onSelect
        _viewport = State(initialValue: initialViewport)
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let layout = layoutCache.layout(for: aggregate, scale: viewport.clamped(in: size).scale(in: size))
            let marks = layout.marks, clusters = layout.clusters, maximum = layout.maximum
            let outlines = activeGeometry
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    canvas(size: size, clusters: clusters, maximum: maximum, stats: layout.statsByCode, outlines: outlines)
                    MapScrollCatcher { handleScroll($0, in: size) }
                        .allowsHitTesting(false)
                    tooltip(in: size, clusters: clusters)
                }
                .contentShape(Rectangle())
                .gesture(pan(in: size))
                .simultaneousGesture(zoomGesture(in: size))
                .simultaneousGesture(SpatialTapGesture().onEnded { select(at: $0.location, in: size, clusters: clusters, maximum: maximum, outlines: outlines) })
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p):
                        pointer.location = p
                        let h = MapHitTesting.hit(at: p, in: size, viewport: viewport, clusters: clusters, geometry: outlines,
                                                  maximumConnections: maximum)
                        if h != hover { hover = h }
                    case .ended:
                        hover = nil
                    }
                }
                .pointerStyle(isDragging ? .grabActive : (hover == nil ? .grabIdle : .link))
                .contextMenu {
                    if let homeMenu {
                        // The pointer stays where the right-click was while the menu is open.
                        homeMenu.items { geoPoint(atScreen: pointer.location ?? .zero, in: size) }
                    }
                }
                .focusable()
                .focusEffectDisabled()
                .onKeyPress(phases: [.down, .repeat]) { handleKey($0, in: size, marks: marks) }
                .accessibilityRepresentation { accessibleList }

                controls(in: size, marks: marks)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(10)
            }
            .onChange(of: selection) { _, new in reveal(new, in: size) }
            .onChange(of: size) { _, new in viewport = viewport.clamped(in: new) }
        }
        .background(Theme.cardBackground.overlay(Color.blue.opacity(0.04)))
    }

    /// The latitude and longitude under a point of the view, or nil off the drawn map.
    private func geoPoint(atScreen point: CGPoint, in size: CGSize) -> GeoPoint? {
        let base = viewport.clamped(in: size).toBase(point, in: size)
        guard base.x >= 0, base.x <= MapProjection.width, base.y >= 0, base.y <= MapProjection.height else { return nil }
        return MapProjection.unproject(base)
    }

    private var activeGeometry: MapGeometry {
        if viewport.zoom >= Self.detailZoom, let detail { return detail }
        return geometry
    }

    // MARK: - Drawing

    private func canvas(size: CGSize, clusters: [MapCluster], maximum: Int, stats: [String: CountryStat], outlines: MapGeometry) -> some View {
        Canvas(rendersAsynchronously: false) { context, canvasSize in
            let vp = viewport.clamped(in: canvasSize)
            let scale = vp.scale(in: canvasSize)
            guard scale > 0 else { return }

            // Line widths are divided by the scale so strokes stay hairlines at any zoom.
            var world = context
            world.concatenate(vp.transform(in: canvasSize))
            world.fill(outlines.landPath, with: .color(.primary.opacity(0.10)))
            let maxVolume = max(aggregate.maxCountryConnections, 1)
            for (code, stat) in stats {
                guard let country = outlines.country(code: code) else { continue }
                let intensity = 0.18 + 0.42 * (Double(stat.connections) / Double(maxVolume)).squareRoot()
                let base: Color = stat.denied >= stat.connections ? Theme.denied : Theme.accent
                world.fill(country.path, with: .color(base.opacity(intensity)))
            }
            world.stroke(outlines.landPath, with: .color(.primary.opacity(0.28)), style: StrokeStyle(lineWidth: 0.5 / scale, lineJoin: .round))
            if case .country(let hovered) = hover, hovered != selection.countryCode, let g = outlines.country(code: hovered) {
                world.fill(g.path, with: .color(.primary.opacity(0.10)))
            }
            if let code = selection.countryCode, let g = outlines.country(code: code) {
                world.fill(g.path, with: .color(Theme.accent.opacity(selection.cityID == nil ? 0.45 : 0.25)))
                world.stroke(g.path, with: .color(Theme.accent), style: StrokeStyle(lineWidth: 1.6 / scale, lineJoin: .round))
            }

            let homeScreen = home.map { vp.toScreen($0, in: canvasSize) }
            if showLines, let homeScreen {
                for emphasised in [false, true] {
                    for cluster in clusters where isEmphasised(cluster) == emphasised {
                        let end = vp.toScreen(cluster.base, in: canvasSize)
                        guard hypot(end.x - homeScreen.x, end.y - homeScreen.y) > 2 else { continue }
                        var arc = Path()
                        arc.move(to: homeScreen)
                        arc.addQuadCurve(to: end, control: MapArc.control(from: homeScreen, to: end))
                        let colour: Color = cluster.isDenied ? Theme.denied : Theme.accent
                        let style = StrokeStyle(lineWidth: emphasised ? 2.4 : 1.2, lineCap: .round,
                                                dash: cluster.isDenied ? (emphasised ? [5, 4] : [3, 3]) : [])
                        context.stroke(arc, with: .color(colour.opacity(emphasised ? 0.95 : (cluster.isDenied ? 0.5 : 0.32))), style: style)
                    }
                }
            }

            // Markers, largest first so small ones stay on top.
            let visible = CGRect(origin: .zero, size: canvasSize).insetBy(dx: -30, dy: -30)
            var placed: [(cluster: MapCluster, centre: CGPoint, diameter: CGFloat)] = []
            for cluster in clusters {
                let c = vp.toScreen(cluster.base, in: canvasSize)
                guard visible.contains(c) else { continue }
                let d = MapPinMark.diameter(connections: cluster.connections, maximum: maximum)
                placed.append((cluster, c, d))
                let rect = CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
                let fill: Color = cluster.isDenied ? Theme.denied : Theme.accent
                if cluster.isGroup {
                    // A second disc behind reads as a stack: several places share this marker.
                    let behind = rect.offsetBy(dx: 3, dy: -3)
                    context.fill(Path(ellipseIn: behind), with: .color(fill.opacity(0.55)))
                    context.stroke(Path(ellipseIn: behind), with: .color(.white.opacity(0.9)), lineWidth: 1.5)
                }
                let isSelected = isSelected(cluster)
                let isHovered = hover == .pin(id: cluster.id, countryCode: cluster.countryCode)
                if isSelected || isHovered {
                    context.stroke(Path(ellipseIn: rect.insetBy(dx: -4, dy: -4)), with: .color(.primary.opacity(isSelected ? 0.9 : 0.5)), lineWidth: 2)
                }
                context.fill(Path(ellipseIn: rect), with: .color(fill))
                context.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.9)), lineWidth: 1.5)
                if d >= 22 {
                    let text = context.resolve(Text(MapPinMark.label(for: cluster.connections)).font(.system(size: 10, weight: .bold)).monospacedDigit().foregroundStyle(.white))
                    // Only when the count fits inside the disc; the tooltip has it otherwise.
                    if text.measure(in: CGSize(width: 200, height: 40)).width <= d - 6 { context.draw(text, at: c, anchor: .center) }
                }
            }

            if vp.zoom >= Self.labelZoom { drawLabels(placed, in: &context, size: canvasSize) }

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

    /// City names beside their markers, busiest first; a name that would overlap a marker or an earlier name is skipped.
    private func drawLabels(_ placed: [(cluster: MapCluster, centre: CGPoint, diameter: CGFloat)], in context: inout GraphicsContext, size: CGSize) {
        var taken = placed.map { CGRect(x: $0.centre.x - $0.diameter / 2, y: $0.centre.y - $0.diameter / 2, width: $0.diameter, height: $0.diameter) }
        let bounds = CGRect(origin: .zero, size: size)
        for item in placed {
            let name = item.cluster.leader.name
            guard !name.isEmpty else { continue }
            let title = item.cluster.isGroup ? "\(name) +\(item.cluster.members.count - 1)" : name
            let selected = isSelected(item.cluster)
            let text = context.resolve(Text(title).font(.system(size: 11, weight: selected ? .bold : .semibold)).foregroundStyle(.primary))
            let measured = text.measure(in: CGSize(width: 220, height: 30))
            // Right of the marker, else left of it.
            let y = item.centre.y - measured.height / 2
            let candidates = [CGRect(x: item.centre.x + item.diameter / 2 + 4, y: y, width: measured.width, height: measured.height),
                              CGRect(x: item.centre.x - item.diameter / 2 - 4 - measured.width, y: y, width: measured.width, height: measured.height)]
            guard let rect = candidates.first(where: { r in
                bounds.contains(r) && !taken.contains { $0.intersects(r.insetBy(dx: -2, dy: -1)) }
            }) else { continue }
            taken.append(rect)
            // A soft halo keeps the name readable over outlines and arcs.
            var halo = context
            halo.addFilter(.shadow(color: Color(nsColor: .windowBackgroundColor), radius: 2))
            halo.draw(text, at: CGPoint(x: rect.minX, y: rect.midY), anchor: .leading)
            context.draw(text, at: CGPoint(x: rect.minX, y: rect.midY), anchor: .leading)
        }
    }

    /// A selected city rings its marker; a selected country rings every marker holding one of its places.
    private func isSelected(_ cluster: MapCluster) -> Bool {
        if let city = selection.cityID { return cluster.contains(placeID: city) }
        guard let code = selection.countryCode else { return false }
        return cluster.members.contains { $0.countryCode == code }
    }

    private func isEmphasised(_ cluster: MapCluster) -> Bool {
        if let city = selection.cityID { return cluster.contains(placeID: city) }
        guard let code = selection.countryCode else { return false }
        return cluster.members.contains { $0.countryCode == code }
    }

    // MARK: - Tooltip

    @ViewBuilder private func tooltip(in size: CGSize, clusters: [MapCluster]) -> some View {
        if !isDragging, let hover, let content = tooltipContent(for: hover, clusters: clusters) {
            Tooltip(content: content, pointer: pointer, size: size)
        }
    }

    private struct TooltipContent { var title: String; var subtitle: String?; var lines: [String]; var hint: String? }

    /// Follows the pointer. Only this view reads the pointer's position, so moving the mouse redraws the tooltip
    /// and not the map under it.
    private struct Tooltip: View {
        let content: TooltipContent
        let pointer: MapPointer
        let size: CGSize

        var body: some View {
            let point = pointer.location ?? .zero
            VStack(alignment: .leading, spacing: 2) {
                Text(content.title).font(.callout.weight(.semibold))
                if let subtitle = content.subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                ForEach(content.lines, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).tabularNumbers() }
                if let hint = content.hint { Text(hint).font(.caption2).foregroundStyle(.tertiary).padding(.top, 2) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
            .fixedSize()
            .offset(x: min(point.x + 14, max(size.width - 240, 0)), y: max(point.y - 64, 4))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private static func lines(connections: Int, denied: Int, apps: Int?, bytes: UInt64?) -> [String] {
        var allowed = "\(Formatting.count(connections - denied)) allowed"
        if denied > 0 { allowed += ", \(Formatting.count(denied)) denied" }
        var out = [allowed]
        if let apps { out.append("\(apps) \(apps == 1 ? "application" : "applications")") }
        if let bytes { out.append("Data \(Formatting.bytes(bytes))") }
        return out
    }

    private func tooltipContent(for hit: MapHit, clusters: [MapCluster]) -> TooltipContent? {
        switch hit {
        case .pin(let id, _):
            guard let cluster = clusters.first(where: { $0.id == id }) else { return nil }
            if cluster.isGroup {
                let names = cluster.members.prefix(3).compactMap { aggregate.pin(id: $0.id)?.placeName }
                let more = cluster.members.count - names.count
                let countries = cluster.countryCodes.compactMap { aggregate.stat(for: $0)?.country }
                return TooltipContent(title: "\(cluster.members.count) places",
                                      subtitle: names.joined(separator: ", ") + (more > 0 ? " and \(more) more" : ""),
                                      lines: Self.lines(connections: cluster.connections, denied: cluster.denied, apps: nil, bytes: nil)
                                        + (countries.count > 1 ? [countries.prefix(3).joined(separator: ", ")] : []),
                                      hint: "Click to zoom in")
            }
            guard let pin = aggregate.pin(id: cluster.leader.id) else { return nil }
            return TooltipContent(title: pin.placeName, subtitle: pin.hasCity ? pin.country : nil,
                                  lines: Self.lines(connections: pin.connections, denied: pin.denied, apps: aggregate.pinApps[pin.id],
                                                    bytes: aggregate.pinBytes[pin.id] ?? 0),
                                  hint: nil)
        case .country(let code):
            let name = activeGeometry.country(code: code)?.name ?? geometry.country(code: code)?.name ?? code
            guard let stat = aggregate.stat(for: code) else { return TooltipContent(title: name, lines: ["No connections"]) }
            let cities = aggregate.cities(in: code).count
            return TooltipContent(title: stat.country, subtitle: cities > 0 ? "\(cities) \(cities == 1 ? "city" : "cities")" : nil,
                                  lines: Self.lines(connections: stat.connections, denied: stat.denied, apps: aggregate.countryApps[code], bytes: stat.bytes),
                                  hint: nil)
        }
    }

    // MARK: - Selection

    private func select(at point: CGPoint, in size: CGSize, clusters: [MapCluster], maximum: Int, outlines: MapGeometry) {
        let hit = MapHitTesting.hit(at: point, in: size, viewport: viewport, clusters: clusters, geometry: outlines, maximumConnections: maximum)
        switch hit {
        case .pin(let id, let code):
            guard let cluster = clusters.first(where: { $0.id == id }) else { return }
            if cluster.isGroup {
                let bounds = cluster.bounds
                // Places that share one position can never split: select their country instead.
                if max(bounds.width, bounds.height) * viewport.scale(in: size) > 1, viewport.zoom < MapViewport.maxZoom {
                    animate(to: MapViewport.fitting(bounds, in: size, margin: 80, maxZoom: MapViewport.maxZoom))
                    return
                }
                tap(MapSelection(countryCode: code, cityID: nil))
            } else {
                let place = cluster.leader
                tap(MapSelection(countryCode: place.countryCode, cityID: place.name.isEmpty ? nil : place.id))
            }
        case .country(let code):
            tap(MapSelection(countryCode: code, cityID: nil))
        case nil:
            tap(MapSelection())
        }
    }

    private func tap(_ new: MapSelection) {
        tapped = new
        onSelect(new)
    }

    /// Brings a selection chosen elsewhere (the side panel, the list) into view.
    private func reveal(_ selection: MapSelection, in size: CGSize) {
        guard selection != tapped else { return }
        tapped = nil
        let target: CGPoint?
        if let city = aggregate.pin(id: selection.cityID) {
            target = MapProjection.project(latitude: city.latitude, longitude: city.longitude)
        } else if let code = selection.countryCode {
            target = geometry.country(code: code)?.labelPoint
        } else {
            target = nil
        }
        guard let target else { return }
        var revealed = viewport.revealing(target, in: size)
        // A city chosen from the list is zoomed to, so it is not hidden inside a group.
        if selection.cityID != nil, revealed.zoom < 4 {
            revealed = revealed.zoomed(by: 4 / revealed.zoom, about: revealed.toScreen(target, in: size), in: size)
            revealed.center = target
            revealed = revealed.clamped(in: size)
        }
        animate(to: revealed)
    }

    private func animate(to target: MapViewport) {
        if reduceMotion { viewport = target } else { withAnimation(.smooth(duration: 0.35)) { viewport = target } }
    }

    // MARK: - Gestures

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

    private func handleScroll(_ event: MapScrollEvent, in size: CGSize) -> Bool {
        if event.isPrecise && !event.commandHeld {
            viewport = viewport.panned(by: event.delta, in: size)
        } else {
            let factor = exp(event.delta.height * (event.isPrecise ? 0.01 : 0.12))
            viewport = viewport.zoomed(by: factor, about: event.location, in: size)
        }
        return true
    }

    private func handleKey(_ press: KeyPress, in size: CGSize, marks: [MapPinMark]) -> KeyPress.Result {
        let step: CGFloat = 40
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        switch press.key {
        case .leftArrow: viewport = viewport.panned(by: CGSize(width: step, height: 0), in: size)
        case .rightArrow: viewport = viewport.panned(by: CGSize(width: -step, height: 0), in: size)
        case .upArrow: viewport = viewport.panned(by: CGSize(width: 0, height: step), in: size)
        case .downArrow: viewport = viewport.panned(by: CGSize(width: 0, height: -step), in: size)
        case .escape:
            guard selection != MapSelection() else { return .ignored }
            onSelect(selection.cityID != nil ? MapSelection(countryCode: selection.countryCode) : MapSelection())
        default:
            switch press.characters {
            case "+", "=": viewport = viewport.zoomed(by: 1.5, about: centre, in: size)
            case "-", "_": viewport = viewport.zoomed(by: 1 / 1.5, about: centre, in: size)
            case "0": resetView()
            case "f", "F": fitToData(marks, in: size)
            default: return .ignored
            }
        }
        return .handled
    }

    private func resetView() { animate(to: MapViewport()) }

    private static func dataBounds(_ marks: [MapPinMark]) -> CGRect {
        marks.reduce(CGRect.null) { $0.union(CGRect(origin: $1.base, size: .zero)) }
    }

    private func fitToData(_ marks: [MapPinMark], in size: CGSize) {
        let bounds = Self.dataBounds(marks)
        guard !bounds.isNull else { return }
        animate(to: MapViewport.fitting(bounds, in: size))
    }

    // MARK: - Controls

    private func controls(in size: CGSize, marks: [MapPinMark]) -> some View {
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        let fitted = Self.dataBounds(marks).isNull ? nil : MapViewport.fitting(Self.dataBounds(marks), in: size)
        return VStack(spacing: 0) {
            controlButton("Zoom In", systemImage: "plus", disabled: viewport.zoom >= MapViewport.maxZoom) {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { viewport = viewport.zoomed(by: 1.6, about: centre, in: size) }
            }
            Divider().frame(width: 28)
            controlButton("Zoom Out", systemImage: "minus", disabled: viewport.zoom <= MapViewport.minZoom) {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { viewport = viewport.zoomed(by: 1 / 1.6, about: centre, in: size) }
            }
            Divider().frame(width: 28)
            controlButton("Fit to Connections", systemImage: "arrow.up.left.and.down.right.magnifyingglass",
                          disabled: fitted == nil || fitted == viewport.clamped(in: size)) { fitToData(marks, in: size) }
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

    // MARK: - Accessibility

    private var accessibleList: some View {
        List {
            ForEach(aggregate.countries) { stat in
                Button { onSelect(MapSelection(countryCode: stat.countryCode)) } label: {
                    Text("\(stat.country), \(Formatting.count(stat.connections)) \(stat.connections == 1 ? "connection" : "connections")"
                         + (stat.denied > 0 ? ", \(Formatting.count(stat.denied)) denied" : "") + ", \(Formatting.bytes(stat.bytes))")
                }
                .accessibilityAddTraits(stat.countryCode == selection.countryCode && selection.cityID == nil ? .isSelected : [])
                if stat.countryCode == selection.countryCode {
                    ForEach(aggregate.cities(in: stat.countryCode)) { pin in
                        Button { onSelect(MapSelection(countryCode: pin.countryCode, cityID: pin.id)) } label: {
                            Text("\(pin.placeName), \(Formatting.count(pin.connections)) \(pin.connections == 1 ? "connection" : "connections")"
                                 + (pin.denied > 0 ? ", \(Formatting.count(pin.denied)) denied" : ""))
                        }
                        .accessibilityAddTraits(pin.id == selection.cityID ? .isSelected : [])
                    }
                }
            }
        }
        .accessibilityLabel("Connection map")
    }
}

/// Where the pointer is over a map. A reference on purpose: the map writes it on every mouse move without reading
/// it in its own body, so the map is not drawn again for each move. Views that show it read it themselves.
@Observable
final class MapPointer {
    var location: CGPoint?
}

/// The markers for one set of places at one zoom. Clustering depends on the zoom only, so panning, hovering and
/// selecting reuse the last result instead of grouping every place again.
final class MapLayoutCache {
    struct Layout {
        var marks: [MapPinMark] = []
        var statsByCode: [String: CountryStat] = [:]
        var clusters: [MapCluster] = []
        var maximum = 0
    }

    private var aggregate: MapAggregate?
    private var scale: CGFloat = 0
    private var layout = Layout()

    func layout(for aggregate: MapAggregate, scale: CGFloat) -> Layout {
        let sameData = self.aggregate == aggregate
        if !sameData {
            self.aggregate = aggregate
            layout.marks = aggregate.marks()
            layout.statsByCode = Dictionary(aggregate.countries.map { ($0.countryCode, $0) }, uniquingKeysWith: { a, _ in a })
        }
        if !sameData || scale != self.scale {
            self.scale = scale
            layout.clusters = MapClustering.cluster(layout.marks, scale: scale)
            layout.maximum = layout.clusters.map(\.connections).max() ?? 0
        }
        return layout
    }
}
