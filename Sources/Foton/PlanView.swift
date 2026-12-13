import AppKit
import FotonCore
import simd
import SwiftUI

enum PlanTool: String, CaseIterable {
    case move = "Mover"
    case rotate = "Rotar"
    case aim = "Apuntar"
    case strip = "Tira"
    case pan = "Vista"
}

/// Top-down view of the whole venue. X is left→right, Z grows towards the audience (down on screen).
struct PlanView: View {
    @Environment(ShowController.self) private var controller
    @State private var tool: PlanTool = .move
    @State private var drag: DragState?
    @State private var zoom = 1.0
    @State private var pan = CGSize.zero
    @State private var panStart: CGSize?
    @State private var zoomStart: Double?
    @State private var marquee: CGRect?
    @State private var rotateLast: Double?
    @State private var hover: SIMD2<Double>?
    @AppStorage("planSnap") private var snap = true
    // LED strip tool: the line being drawn (x, z) and its settings.
    @State private var stripPoints: [SIMD2<Double>] = []
    @State private var lastStripClick: Date?
    /// nil = from the length and the density.
    @State private var stripPixels: Int?
    /// nil = the next free address.
    @State private var stripAddress: Int?
    @AppStorage("stripHeight") private var stripHeight = 0.0
    @AppStorage("stripDensity") private var stripDensity = 60.0
    @AppStorage("stripType") private var stripType: LEDPixelType = .rgb
    @AppStorage("stripUniverse") private var stripUniverse = 1

    private struct DragState {
        var startWorld: SIMD2<Double>
        var startPositions: [UUID: Vec3]
    }

    static let snapStep = 0.25

    var body: some View {
        let _ = stripPoints
        GeometryReader { geo in
            let map = PlanMapping(size: geo.size, venue: controller.show.venue, zoom: zoom, pan: pan)
            // Only the canvas follows the engine (effects, fades, followers); the toolbar, labels and
            // overlays around it don't redraw at UI rate.
            LiveCanvas { ctx in draw(ctx, map) }
                // Names and numbers in their own layer: resolving 100+ texts is the costliest part of a
                // redraw, and they only change with the patch or the selection, not with the engine.
                .overlay { PlanLabels(map: map).allowsHitTesting(false) }
                .background(Color(nsColor: .underPageBackgroundColor))
                .gesture(dragGesture(map))
                .simultaneousGesture(MagnifyGesture()
                    .onChanged { value in
                        let start = zoomStart ?? zoom
                        zoomStart = start
                        zoom = min(max(start * value.magnification, 0.2), 30)
                    }
                    .onEnded { _ in zoomStart = nil })
                .onContinuousHover { phase in
                    if case .active(let p) = phase { hover = map.world(p) } else { hover = nil }
                }
                .overlay(alignment: .topLeading) { toolbar }
                .overlay(alignment: .topTrailing) {
                    if tool == .strip { stripPanel(map) }
                }
                .overlay(alignment: .bottomLeading) {
                    Text(help).font(.caption).foregroundStyle(.secondary).padding(8)
                }
                .overlay(alignment: .bottomTrailing) {
                    if let hover {
                        Text(String(format: "x %.2f  z %.2f m", hover.x, hover.y))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).padding(8)
                    }
                }
        }
    }

    private var help: String {
        switch tool {
        case .move: "Arrastra luminarias para moverlas (⇧ añade a la selección). Arrastra en vacío para seleccionar con un recuadro."
        case .rotate: "Arrastra a izquierda o derecha para girar la selección alrededor de su centro (⌥: cada una sobre sí misma)."
        case .aim: "Arrastra un marcador para moverlo; si lo agarras con luminarias seleccionadas, pasan a seguirlo. ⇧⌘T: dejar de seguir."
        case .strip: "Clic para cada esquina de la tira (o arrastra un tramo recto); ⇧ ajusta a 45°. Doble clic o ↩ la crea, ⎋ la descarta."
        case .pan: "Arrastra para desplazar la vista. Pellizca el trackpad para hacer zoom."
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Picker("Herramienta", selection: $tool) {
                ForEach(PlanTool.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 320)
            ControlGroup {
                Button { zoom = max(zoom / 1.4, 0.2) } label: { Image(systemName: "minus.magnifyingglass") }
                Button { zoom = 1; pan = .zero } label: { Image(systemName: "arrow.up.left.and.down.right.magnifyingglass") }
                    .help("Ver todo el venue")
                Button { zoom = min(zoom * 1.4, 30) } label: { Image(systemName: "plus.magnifyingglass") }
            }
            .frame(width: 96)
            Toggle(isOn: $snap) { Image(systemName: "squareshape.split.2x2.dotted") }
                .toggleStyle(.button)
                .help("Imán: al mover, ajusta a una grilla de \(String(format: "%.2f", Self.snapStep)) m")
            Button("Disposición…") { controller.sideDrawer = .arrange }
                .help("Círculo, arco, línea o grilla con la selección; alinear, distribuir, girar")
            Button("Venue…") { controller.sideDrawer = .venue }
                .help("Tamaño del lugar y sus zonas: escenario, pista, FOH, truss…")
        }
        .controlSize(.small)
        .padding(10)
    }

    // MARK: Drawing

    private func draw(_ ctx: GraphicsContext, _ map: PlanMapping) {
        let show = controller.show
        drawVenue(ctx, map, show.venue)

        let live = controller.liveFixtures
        // Beams: line to the floor hit and a footprint circle
        for f in live {
            let color = beamColor(f)
            guard let hit = Spatial.floorHit(of: f) else { continue }
            let from = map.point(f.position.x, f.position.z), to = map.point(hit.x, hit.z)
            let distance = simd_distance(hit, f.position.simd)
            let radius = distance * tan(f.beamAngle / 2 * .pi / 180) * map.scale
            var line = Path(); line.move(to: from); line.addLine(to: to)
            ctx.stroke(line, with: .color(color.opacity(0.5)), lineWidth: 1)
            let spot = CGRect(x: to.x - radius, y: to.y - radius, width: radius * 2, height: radius * 2)
            ctx.fill(Path(ellipseIn: spot), with: .color(color.opacity(0.25 * max(f.state[.intensity], 0.15))))
        }

        // Markers: movement path, crosshair and name
        let positions = controller.liveMarkerPositions
        for marker in show.markers {
            let color = Color(hue: marker.hue, saturation: 0.9, brightness: 1)
            let active = marker.id == controller.activeMarkerID
            let spatial = marker.spatial
            if spatial.effect != .none {
                var path = Path()
                for i in 0...120 {
                    let o = spatial.effect.offset(time: Double(i) / 120, radius: spatial.radius, speed: 1)
                    let p = map.point(spatial.center.x + o.x, spatial.center.z + o.z)
                    i == 0 ? path.move(to: p) : path.addLine(to: p)
                }
                ctx.stroke(path, with: .color(color.opacity(active ? 0.6 : 0.3)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            let position = positions[marker.id] ?? spatial.center
            let t = map.point(position.x, position.z)
            let size: CGFloat = active ? 11 : 8
            var cross = Path()
            cross.move(to: CGPoint(x: t.x - size, y: t.y)); cross.addLine(to: CGPoint(x: t.x + size, y: t.y))
            cross.move(to: CGPoint(x: t.x, y: t.y - size)); cross.addLine(to: CGPoint(x: t.x, y: t.y + size))
            ctx.stroke(cross, with: .color(color), lineWidth: active ? 2.5 : 1.5)
            ctx.stroke(Path(ellipseIn: CGRect(x: t.x - 6, y: t.y - 6, width: 12, height: 12)), with: .color(color), lineWidth: 1.5)
            ctx.draw(Text(marker.name).font(.caption2.bold()).foregroundStyle(color), at: CGPoint(x: t.x, y: t.y - size - 8))
        }

        // Fixtures (their names and selection order are drawn by `PlanLabels`).
        for f in live {
            let p = map.point(f.position.x, f.position.z)
            let selected = controller.selection.contains(f.id)
            if f.isStrip {
                drawStrip(ctx, map, f, selected: selected)
                continue
            }
            let r: CGFloat = f.profile.isMovingHead ? 9 : 7
            let facing = f.planFacing
            let shape: Path
            if f.isBar {
                // Bars lie along their local X (perpendicular to where they face).
                let length = max(0.9 * map.scale, 16), thickness = max(0.16 * map.scale, 6)
                let angle = atan2(facing.y, facing.x) + .pi / 2
                shape = Path(roundedRect: CGRect(x: -length / 2, y: -thickness / 2, width: length, height: thickness), cornerRadius: 2)
                    .applying(CGAffineTransform(rotationAngle: angle).concatenating(CGAffineTransform(translationX: p.x, y: p.y)))
            } else {
                let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
                shape = f.profile.isMovingHead ? Path(roundedRect: rect, cornerRadius: 3) : Path(ellipseIn: rect)
            }
            let cellCount = f.mode.cellCount
            if f.isBar && cellCount > 1 {
                // One segment per cell, with its own color and level.
                let length = max(0.9 * map.scale, 16), thickness = max(0.16 * map.scale, 6)
                let angle = atan2(facing.y, facing.x) + .pi / 2
                let place = CGAffineTransform(rotationAngle: angle).concatenating(CGAffineTransform(translationX: p.x, y: p.y))
                let w = length / Double(cellCount)
                for n in 1...cellCount {
                    let rect = CGRect(x: -length / 2 + w * Double(n - 1) + 0.5, y: -thickness / 2, width: w - 1, height: thickness)
                    let s = f.state
                    let color = f.mode.has(.red)
                        ? Color(red: s.value(.red, cell: n), green: s.value(.green, cell: n), blue: s.value(.blue, cell: n))
                        : Color(red: 1, green: 0.9, blue: 0.7)
                    let level = s.cells[n]?.values[.intensity] ?? 1
                    ctx.fill(Path(rect).applying(place), with: .color(color.opacity(0.2 + 0.8 * s[.intensity] * level)))
                }
            } else {
                ctx.fill(shape, with: .color(beamColor(f).opacity(0.25 + 0.75 * f.state[.intensity])))
            }
            ctx.stroke(shape, with: .color(selected ? .accentColor : .primary.opacity(0.6)), lineWidth: selected ? 2.5 : 1)
            // Front of the fixture.
            var front = Path()
            front.move(to: p)
            front.addLine(to: CGPoint(x: p.x + facing.x * (r + 7), y: p.y + facing.y * (r + 7)))
            ctx.stroke(front, with: .color(selected ? .accentColor : .primary.opacity(0.5)), lineWidth: 1.5)
        }

        if tool == .strip { drawStripDraft(ctx, map) }
    }

    // MARK: LED strips

    private func drawStrip(_ ctx: GraphicsContext, _ map: PlanMapping, _ f: Fixture, selected: Bool) {
        let path = f.stripWorldPath
        guard path.count >= 2 else { return }
        var line = Path()
        for (i, p) in path.enumerated() {
            let s = map.point(p.x, p.z)
            i == 0 ? line.move(to: s) : line.addLine(to: s)
        }
        let thickness = max(0.05 * map.scale, 5)
        ctx.stroke(line, with: .color(selected ? .accentColor : .primary.opacity(0.45)),
                   style: StrokeStyle(lineWidth: thickness + (selected ? 4 : 2), lineCap: .round, lineJoin: .round))
        ctx.stroke(line, with: .color(.black.opacity(0.85)), style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round))
        let cells = f.cellLocalPoints(barLength: 0.9)
        guard !cells.isEmpty else { return }
        let o = Spatial.orientation(f.rotation)
        let pitch = LEDStrip.length(f.stripPath ?? []) / Double(cells.count) * map.scale
        let d = max(min(thickness * 0.8, pitch * 0.85), 1.5)
        for (i, local) in cells.enumerated() {
            let w = f.position.simd + o.act(local)
            let c = map.point(w.x, w.z)
            let rgb = f.stripPixelColor(cell: i + 1)
            let color = Color(red: rgb.x, green: rgb.y, blue: rgb.z)
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)), with: .color(color))
        }
    }

    /// The strip being drawn: its corners, a rubber band to the pointer and the pixels it would get.
    private func drawStripDraft(_ ctx: GraphicsContext, _ map: PlanMapping) {
        guard let first = stripPoints.first else { return }
        var line = Path()
        line.move(to: map.point(first.x, first.y))
        for p in stripPoints.dropFirst() { line.addLine(to: map.point(p.x, p.y)) }
        ctx.stroke(line, with: .color(.orange), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        if let hover, let last = stripPoints.last {
            let next = stripConstrained(hover)
            var band = Path()
            band.move(to: map.point(last.x, last.y))
            band.addLine(to: map.point(next.x, next.y))
            ctx.stroke(band, with: .color(.orange.opacity(0.7)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            let tip = map.point(next.x, next.y)
            ctx.draw(Text(String(format: "%.2f m", simd_distance(last, next))).font(.caption2.monospacedDigit()).foregroundStyle(.orange),
                     at: CGPoint(x: tip.x + 8, y: tip.y - 10), anchor: .leading)
        }
        if stripPoints.count >= 2 {
            for p in LEDStrip.pixelPoints(stripWorldPoints, count: min(stripPixelCount, 2000)) {
                let c = map.point(p.x, p.z)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 1.5, y: c.y - 1.5, width: 3, height: 3)), with: .color(.white.opacity(0.9)))
            }
        }
        for p in stripPoints {
            let c = map.point(p.x, p.y)
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(.orange))
        }
    }

    private var stripWorldPoints: [Vec3] { stripPoints.map { Vec3($0.x, stripHeight, $0.y) } }
    private var stripLength: Double { LEDStrip.length(stripWorldPoints) }
    private var stripPixelCount: Int { stripPixels ?? max(Int((stripLength * stripDensity).rounded()), 1) }

    private var stripSpec: LEDStripSpec {
        let patch = stripUniverse >= 1 ? controller.nextStripPatch(universe: stripUniverse, type: stripType) : (universe: 0, address: 0)
        return LEDStripSpec(name: controller.nextStripName, points: stripWorldPoints, pixels: stripPixelCount, type: stripType,
                            universe: stripUniverse >= 1 ? (stripAddress == nil ? patch.universe : stripUniverse) : 0,
                            address: stripUniverse >= 1 ? (stripAddress ?? patch.address) : 0)
    }

    /// Grid snap, then ⇧ keeps the new side at a multiple of 45° from the last corner.
    private func stripConstrained(_ p: SIMD2<Double>) -> SIMD2<Double> {
        var p = p
        if snap { p = (p / Self.snapStep).rounded(.toNearestOrAwayFromZero) * Self.snapStep }
        if NSEvent.modifierFlags.contains(.shift), let last = stripPoints.last {
            let d = p - last
            let step = Double.pi / 4
            let angle = (atan2(d.y, d.x) / step).rounded() * step
            p = last + SIMD2(cos(angle), sin(angle)) * simd_length(d)
        }
        return p
    }

    private func stripClick(_ value: DragGesture.Value, _ map: PlanMapping) {
        let dragged = hypot(value.translation.width, value.translation.height) > 6
        if dragged {
            if stripPoints.isEmpty { stripPoints = [stripConstrained(map.world(value.startLocation))] }
            stripPoints.append(stripConstrained(map.world(value.location)))
            lastStripClick = nil
            return
        }
        if let last = stripPoints.last, let t = lastStripClick, Date().timeIntervalSince(t) < 0.4 {
            let s = map.point(last.x, last.y)
            if hypot(s.x - value.location.x, s.y - value.location.y) < 10 {
                if stripPoints.count >= 2 { finishStrip() }
                return
            }
        }
        let p = stripConstrained(map.world(value.location))
        if let last = stripPoints.last, simd_distance(last, p) < 1e-3 { return }
        stripPoints.append(p)
        lastStripClick = Date()
    }

    private func finishStrip() {
        guard stripPoints.count >= 2, stripLength > 1e-3 else { return }
        controller.addStrip(stripSpec)
        stripPoints = []
        stripPixels = nil
        stripAddress = nil
        lastStripClick = nil
    }

    private func stripPanel(_ map: PlanMapping) -> some View {
        let spec = stripSpec
        let runs = spec.runs
        return VStack(alignment: .leading, spacing: 8) {
            Text("Tira LED").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Tipo")
                    Picker("Tipo", selection: $stripType) {
                        ForEach(LEDPixelType.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Altura")
                    TextField("Altura", value: $stripHeight, format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 70)
                    Text("m").foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Largo")
                    TextField("Largo", value: Binding(
                        get: { (stripLength * 100).rounded() / 100 },
                        set: { length in
                            let world = LEDStrip.resized(stripWorldPoints, to: max(length, 0.01))
                            stripPoints = world.map { SIMD2($0.x, $0.z) }
                        }), format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 70)
                        .disabled(stripPoints.count < 2)
                    Text("m").foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Densidad")
                    Picker("Densidad", selection: Binding(get: { stripDensity }, set: { stripDensity = $0; stripPixels = nil })) {
                        ForEach([10.0, 30, 60, 96, 144], id: \.self) { Text("\(Int($0)) px/m") }
                        if ![10.0, 30, 60, 96, 144].contains(stripDensity) {
                            Text(String(format: "%.0f px/m", stripDensity)).tag(stripDensity)
                        }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Píxeles")
                    TextField("Píxeles", value: Binding(get: { stripPixelCount }, set: { stripPixels = min(max($0, 1), 20_000) }), format: .number)
                        .frame(width: 70)
                    if stripPixels != nil {
                        Button("Auto") { stripPixels = nil }.help("Calcular los píxeles con el largo y la densidad")
                    }
                }
                GridRow {
                    Text("Universo")
                    TextField("Universo", value: Binding(get: { stripUniverse }, set: { stripUniverse = max($0, 0); stripAddress = nil }), format: .number)
                        .frame(width: 70)
                    Text(stripUniverse == 0 ? "sin patch" : "").foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Dirección")
                    TextField("Dirección", value: Binding(get: { spec.address }, set: { stripAddress = min(max($0, 1), 512) }), format: .number)
                        .frame(width: 70)
                        .disabled(stripUniverse == 0)
                    if stripAddress != nil {
                        Button("Auto") { stripAddress = nil }.help("La siguiente dirección libre del universo")
                    }
                }
            }
            Text(stripSummary(spec, runs))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Borrar punto") { _ = stripPoints.popLast() }
                    .keyboardShortcut(.delete, modifiers: [])
                    .disabled(stripPoints.isEmpty)
                Button("Descartar") { stripPoints = []; lastStripClick = nil }
                    .keyboardShortcut(.cancelAction)
                    .disabled(stripPoints.isEmpty)
                Spacer()
                Button("Crear tira") { finishStrip() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(stripPoints.count < 2)
            }
        }
        .controlSize(.small)
        .padding(10)
        .frame(width: 270)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding(10)
    }

    private func stripSummary(_ spec: LEDStripSpec, _ runs: [(first: Int, count: Int, universe: Int, address: Int)]) -> String {
        let channels = spec.pixels * spec.type.channelsPerPixel
        var text = "\(spec.pixels) px · \(channels) canales"
        if stripPoints.count >= 2 { text += String(format: " · %.2f m", stripLength) }
        guard let first = runs.first, let last = runs.last else { return text }
        if spec.universe == 0 {
            text += runs.count > 1 ? " · \(runs.count) tramos sin patch" : " · sin patch"
        } else {
            let end = last.address + last.count * spec.type.channelsPerPixel - 1
            text += " · \(first.universe).\(first.address) → \(last.universe).\(end)"
            if runs.count > 1 { text += " · \(runs.count) universos" }
        }
        if stripPoints.count < 2 { text += "\nDibuja al menos un tramo en la planta." }
        return text
    }

    /// Distance from a point to the nearest side of a polyline (screen points).
    static func distance(from p: CGPoint, toPolyline line: [CGPoint]) -> Double {
        guard let first = line.first else { return .infinity }
        guard line.count > 1 else { return hypot(p.x - first.x, p.y - first.y) }
        var best = Double.infinity
        for (a, b) in zip(line, line.dropFirst()) {
            let ab = CGPoint(x: b.x - a.x, y: b.y - a.y)
            let len2 = ab.x * ab.x + ab.y * ab.y
            let t = len2 > 0 ? min(max(((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / len2, 0), 1) : 0
            best = min(best, hypot(p.x - (a.x + ab.x * t), p.y - (a.y + ab.y * t)))
        }
        return best
    }

    /// Smallest distance between any two points (screen points).
    static func closestDistance(_ points: [CGPoint]) -> Double {
        guard points.count > 1 else { return .infinity }
        var best = Double.infinity
        for i in points.indices {
            for j in points.indices where j > i {
                best = min(best, hypot(points[i].x - points[j].x, points[i].y - points[j].y))
            }
        }
        return best
    }

    private func drawVenue(_ ctx: GraphicsContext, _ map: PlanMapping, _ venue: Venue) {
        let b = venue.bounds
        let room = CGRect(origin: map.point(b.minX, b.minZ),
                          size: CGSize(width: venue.width * map.scale, height: venue.depth * map.scale))
        ctx.fill(Path(room), with: .color(.secondary.opacity(0.06)))
        // Grid: every meter when there's room for it, every 5 m stronger.
        var minor = Path(), major = Path()
        let showMinor = map.scale > 9
        for x in stride(from: b.minX.rounded(.up), through: b.maxX, by: 1) {
            let isMajor = Int(x.rounded()) % 5 == 0
            guard isMajor || showMinor else { continue }
            var line = Path(); line.move(to: map.point(x, b.minZ)); line.addLine(to: map.point(x, b.maxZ))
            if isMajor { major.addPath(line) } else { minor.addPath(line) }
        }
        for z in stride(from: b.minZ.rounded(.up), through: b.maxZ, by: 1) {
            let isMajor = Int(z.rounded()) % 5 == 0
            guard isMajor || showMinor else { continue }
            var line = Path(); line.move(to: map.point(b.minX, z)); line.addLine(to: map.point(b.maxX, z))
            if isMajor { major.addPath(line) } else { minor.addPath(line) }
        }
        ctx.stroke(minor, with: .color(.secondary.opacity(0.12)), lineWidth: 0.5)
        ctx.stroke(major, with: .color(.secondary.opacity(0.28)), lineWidth: 0.8)
        ctx.stroke(Path(room), with: .color(.secondary.opacity(0.7)), lineWidth: 1.5)
        ctx.draw(Text("\(venue.name) · \(Int(venue.width.rounded())) × \(Int(venue.depth.rounded())) m").font(.caption2.bold())
            .foregroundStyle(.secondary), at: CGPoint(x: room.maxX - 6, y: room.maxY - 6), anchor: .bottomTrailing)

        for area in venue.areas {
            let (r, g, bl) = area.kind.rgb
            let color = Color(red: r, green: g, blue: bl)
            let rect = CGRect(x: -area.width / 2 * map.scale, y: -area.depth / 2 * map.scale,
                              width: area.width * map.scale, height: area.depth * map.scale)
            let center = map.point(area.x, area.z)
            let transform = CGAffineTransform(rotationAngle: area.rotation * .pi / 180)
                .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
            let path = (area.shape == .ellipse ? Path(ellipseIn: rect) : Path(rect)).applying(transform)
            if area.kind == .structure {
                ctx.stroke(path, with: .color(color.opacity(0.9)), style: StrokeStyle(lineWidth: 3, dash: [6, 3]))
            } else {
                ctx.fill(path, with: .color(color.opacity(area.kind == .stage ? 0.28 : 0.14)))
                ctx.stroke(path, with: .color(color.opacity(0.75)), lineWidth: 1.2)
            }
            let label = area.name + (area.elevation > 0 ? String(format: " · %.1f m", area.elevation) : "")
            ctx.draw(Text(label).font(.caption2).foregroundStyle(color),
                     at: area.shape == .ellipse && area.kind == .structure ? CGPoint(x: center.x, y: center.y - area.depth / 2 * map.scale - 8) : center)
        }
    }

    private func beamColor(_ f: Fixture) -> Color {
        let s = f.state
        if f.mode.has(.red) || f.mode.has(.cyan) {
            return Color(red: s[.red], green: s[.green], blue: s[.blue])
        }
        return Color(red: 1, green: 0.9, blue: 0.7)
    }

    // MARK: Interaction

    private func dragGesture(_ map: PlanMapping) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let world = map.world(value.location)
                switch tool {
                case .pan:
                    let start = panStart ?? pan
                    panStart = start
                    pan = CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height)
                case .rotate:
                    guard !controller.selection.isEmpty else { return }
                    let angle = Double(value.translation.width) * 0.5
                    let delta = angle - (rotateLast ?? 0)
                    rotateLast = angle
                    controller.rotateSelected(by: delta, asGroup: !NSEvent.modifierFlags.contains(.option))
                case .aim:
                    if value.translation == .zero {
                        // Grab the marker under the pointer, otherwise move the active one.
                        let positions = controller.markerPositions
                        // Only grabbing a marker attaches the selection; clicking elsewhere just moves the
                        // active marker, so heads that were released stay released.
                        if let near = controller.show.markers.first(where: { m in
                            let p = positions[m.id] ?? m.spatial.center
                            let s = map.point(p.x, p.z)
                            return hypot(s.x - value.location.x, s.y - value.location.y) < 14
                        }) {
                            controller.activeMarkerID = near.id
                            if !controller.selection.isEmpty { controller.followSelected() }
                        }
                    }
                    guard var center = controller.activeMarker?.spatial.center else { return }
                    center.x = world.x
                    center.z = world.y
                    controller.setMarkerCenter(controller.activeMarkerID, center)
                case .strip:
                    break
                case .move:
                    if drag == nil && marquee == nil { beginMove(at: value.startLocation, map) }
                    if marquee != nil {
                        marquee = CGRect(x: min(value.startLocation.x, value.location.x), y: min(value.startLocation.y, value.location.y),
                                         width: abs(value.translation.width), height: abs(value.translation.height))
                        return
                    }
                    guard let drag else { return }
                    var delta = world - drag.startWorld
                    if snap, let anchor = drag.startPositions.values.first {
                        // Snap the first fixture to the grid; the rest keep their offsets.
                        let tx = ((anchor.x + delta.x) / Self.snapStep).rounded() * Self.snapStep
                        let tz = ((anchor.z + delta.y) / Self.snapStep).rounded() * Self.snapStep
                        delta = SIMD2(tx - anchor.x, tz - anchor.z)
                    }
                    for (id, start) in drag.startPositions {
                        controller.update(id) { $0.position = Vec3(start.x + delta.x, start.y, start.z + delta.y) }
                    }
                }
            }
            .onEnded { value in
                if tool == .strip { stripClick(value, map) }
                if let rect = marquee {
                    let inside = controller.show.fixtures.filter { rect.contains(map.point($0.position.x, $0.position.z)) }.map(\.id)
                    if NSEvent.modifierFlags.contains(.shift) {
                        controller.selection.formUnion(inside)
                    } else {
                        controller.selection = Set(inside)
                    }
                }
                drag = nil
                marquee = nil
                panStart = nil
                rotateLast = nil
            }
    }

    private func beginMove(at location: CGPoint, _ map: PlanMapping) {
        let hit = controller.show.fixtures.last { f in
            if f.isStrip {
                let line = f.stripWorldPath.map { map.point($0.x, $0.z) }
                return Self.distance(from: location, toPolyline: line) < 8
            }
            let p = map.point(f.position.x, f.position.z)
            return hypot(p.x - location.x, p.y - location.y) < max(12, f.isBar ? 0.45 * map.scale : 0)
        }
        let shift = NSEvent.modifierFlags.contains(.shift)
        guard let hit else {
            // Empty space: start a selection rectangle.
            marquee = CGRect(origin: location, size: .zero)
            return
        }
        if shift {
            controller.selection.formSymmetricDifference([hit.id])
        } else if !controller.selection.contains(hit.id) {
            controller.selection = [hit.id]
        }
        let moving = controller.show.fixtures.filter { controller.selection.contains($0.id) }
        drag = DragState(startWorld: map.world(location),
                         startPositions: Dictionary(uniqueKeysWithValues: moving.map { ($0.id, $0.position) }))
    }
}

/// World (x, z) meters ↔ view points. Zoom 1 fits the whole venue; `pan` shifts the view in points.
/// Fixture names (or numbers when crowded) and selection order on the plan. Separate from the main canvas
/// so the engine's 20 Hz redraws don't re-resolve every label.
private struct PlanLabels: View {
    @Environment(ShowController.self) private var controller
    let map: PlanMapping

    var body: some View {
        let fixtures = controller.show.fixtures
        let order = Dictionary(uniqueKeysWithValues: controller.selectionOrder.enumerated().map { ($1, $0 + 1) })
        Canvas { ctx, _ in
            // Names only when fixtures are far enough apart on screen; otherwise their numbers.
            let crowded = PlanView.closestDistance(fixtures.map { map.point($0.position.x, $0.position.z) }) < 70
            for f in fixtures {
                let p = map.point(f.position.x, f.position.z)
                let r: CGFloat = f.profile.isMovingHead ? 9 : 7
                if crowded {
                    ctx.draw(Text("\(f.number)").font(.system(size: 8).monospacedDigit()).foregroundStyle(.secondary),
                             at: CGPoint(x: p.x, y: p.y + r + 6))
                } else {
                    ctx.draw(Text(f.name).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: p.x, y: p.y + r + 8))
                }
                if order.count > 1, let n = order[f.id] {
                    ctx.draw(Text("\(n)").font(.caption.bold()).foregroundStyle(Color.accentColor),
                             at: CGPoint(x: p.x + r + 7, y: p.y - r - 5))
                }
            }
        }
    }
}

struct PlanMapping {
    let scale: Double
    let origin: CGPoint

    init(size: CGSize, venue: Venue, zoom: Double = 1, pan: CGSize = .zero) {
        let w = venue.width + 2, d = venue.depth + 2
        scale = max(min(size.width / w, size.height / d), 0.5) * zoom
        origin = CGPoint(x: size.width / 2 + pan.width - venue.centerX * scale,
                         y: size.height / 2 + pan.height - venue.centerZ * scale)
    }

    func point(_ x: Double, _ z: Double) -> CGPoint {
        CGPoint(x: origin.x + x * scale, y: origin.y + z * scale)
    }

    func world(_ p: CGPoint) -> SIMD2<Double> {
        SIMD2((p.x - origin.x) / scale, (p.y - origin.y) / scale)
    }
}

/// A canvas that redraws at UI rate while the engine animates. Its own view so that reading the live
/// revision doesn't make the whole plan (toolbar, labels, gestures) rebuild with it.
private struct LiveCanvas: View {
    @Environment(ShowController.self) private var controller
    let draw: (GraphicsContext) -> Void

    var body: some View {
        let _ = controller.liveRevision
        Canvas { ctx, _ in draw(ctx) }
    }
}
