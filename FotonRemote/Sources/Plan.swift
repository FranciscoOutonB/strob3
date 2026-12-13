import FotonCore
import SwiftUI

/// Plan of the rig to pick fixtures by touch, next to every control of the selection.
struct PlanControl: View {
    @Environment(\.ui) private var ui
    /// The fixture controls take the plan's place too.
    @AppStorage("panelExpanded") private var expanded = false

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 8 * ui) {
                if !expanded {
                    PlanPanel().transition(.move(edge: .leading).combined(with: .opacity))
                }
                // A fixed width, whatever the selection holds: the controls scroll inside it.
                SelectionPanel(expanded: $expanded)
                    .frame(width: expanded ? geo.size.width : max(geo.size.width * 0.5, 300 * ui))
            }
            .animation(.easeInOut(duration: 0.25), value: expanded)
        }
    }
}

// MARK: - Plan

/// World (meters, x right, z toward the audience) → screen, framing the venue and every fixture.
struct PlanMap {
    let scale: Double
    let origin: CGPoint

    init(size: CGSize, status: RemoteStatus) {
        var minX = Double.infinity, maxX = -Double.infinity, minZ = Double.infinity, maxZ = -Double.infinity
        func include(_ x: Double, _ z: Double) {
            minX = min(minX, x); maxX = max(maxX, x); minZ = min(minZ, z); maxZ = max(maxZ, z)
        }
        for f in status.fixtures { include(f.x, f.z) }
        let v = status.venue
        if v.count >= 4, v[2] > 0 {
            include(v[0] - v[2] / 2, v[1] - v[3] / 2)
            include(v[0] + v[2] / 2, v[1] + v[3] / 2)
        }
        if !minX.isFinite { minX = -5; maxX = 5; minZ = -5; maxZ = 5 }
        let pad = 1.0
        let w = max(maxX - minX + 2 * pad, 2), d = max(maxZ - minZ + 2 * pad, 2)
        scale = min(size.width / w, size.height / d)
        origin = CGPoint(x: size.width / 2 - (minX + maxX) / 2 * scale, y: size.height / 2 - (minZ + maxZ) / 2 * scale)
    }

    func point(_ x: Double, _ z: Double) -> CGPoint {
        CGPoint(x: origin.x + x * scale, y: origin.y + z * scale)
    }
}

struct PlanPanel: View {
    @Environment(FotonLink.self) private var link
    @Environment(\.ui) private var ui
    /// Taps add to / remove from the selection instead of replacing it.
    @AppStorage("planAdd") private var addMode = false
    @State private var lassoStart: CGPoint?
    @State private var lassoEnd: CGPoint?

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let s = link.status
                let map = PlanMap(size: geo.size, status: s)
                let radius = min(max(map.scale * 0.22, 6), 16) * ui
                Canvas { ctx, _ in
                    draw(ctx, map: map, status: s, radius: radius)
                }
                .overlay {
                    if let a = lassoStart, let b = lassoEnd {
                        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                        Rectangle().stroke(Palette.speed, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                            .background(Rectangle().fill(Palette.speed.opacity(0.12)))
                            .frame(width: r.width, height: r.height)
                            .position(x: r.midX, y: r.midY)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            if hypot(g.translation.width, g.translation.height) > 14 * ui {
                                lassoStart = g.startLocation
                                lassoEnd = g.location
                            }
                        }
                        .onEnded { g in
                            if let a = lassoStart, let b = lassoEnd {
                                let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                                selectInside(r, map: map, status: s)
                            } else {
                                tap(at: g.location, map: map, status: s, radius: radius)
                            }
                            lassoStart = nil
                            lassoEnd = nil
                        }
                )
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 6 * ui) {
                    chip("Agregar", lit: addMode) { addMode.toggle() }
                    chip("Ninguna", lit: false) { link.selectNone() }
                }
                .padding(8 * ui)
            }
            .overlay(alignment: .topTrailing) {
                Text("toca para elegir · arrastra para encerrar")
                    .font(.system(size: 10 * ui)).foregroundStyle(Palette.dim)
                    .padding(10 * ui)
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(Palette.background))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    /// Small pill button floating on the plan.
    private func chip(_ title: String, lit: Bool, _ action: @escaping () -> Void) -> some View {
        Button {
            Haptics.soft()
            action()
        } label: {
            Text(title)
                .font(.system(size: 13 * ui, weight: .bold, design: .rounded))
                .foregroundStyle(lit ? Color.black : Palette.text)
                .padding(.horizontal, 12 * ui).frame(height: 32 * ui)
                .background(Capsule().fill(lit ? Palette.speed : Palette.well.opacity(0.92)))
                .overlay(Capsule().stroke(lit ? Palette.speed : Palette.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func draw(_ ctx: GraphicsContext, map: PlanMap, status s: RemoteStatus, radius: CGFloat) {
        let v = s.venue
        if v.count >= 4, v[2] > 0 {
            let a = map.point(v[0] - v[2] / 2, v[1] - v[3] / 2), b = map.point(v[0] + v[2] / 2, v[1] + v[3] / 2)
            let rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
            ctx.fill(Path(roundedRect: rect, cornerRadius: 6), with: .color(Palette.panel))
            ctx.stroke(Path(roundedRect: rect, cornerRadius: 6), with: .color(Palette.line), lineWidth: 1)
            ctx.draw(Text("PÚBLICO").font(.system(size: 11 * ui, weight: .bold)).foregroundStyle(Palette.dim),
                     at: CGPoint(x: rect.midX, y: rect.maxY - 10 * ui))
        }
        let showNumbers = radius >= 9 * ui || s.fixtures.count <= 60
        for f in s.fixtures {
            let p = map.point(f.x, f.z)
            let dot = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
            let color = Color(red: Double((f.color >> 16) & 0xFF) / 255, green: Double((f.color >> 8) & 0xFF) / 255,
                              blue: Double(f.color & 0xFF) / 255)
            if f.level > 0.02 {
                let glow = dot.insetBy(dx: -radius * 0.8 * f.level, dy: -radius * 0.8 * f.level)
                ctx.fill(Path(ellipseIn: glow), with: .color(color.opacity(0.25 * f.level)))
            }
            ctx.fill(Path(ellipseIn: dot), with: .color(Palette.well))
            ctx.fill(Path(ellipseIn: dot.insetBy(dx: 2, dy: 2)), with: .color(color.opacity(0.15 + 0.85 * f.level)))
            if f.selected {
                ctx.stroke(Path(ellipseIn: dot.insetBy(dx: -3, dy: -3)), with: .color(Palette.speed), lineWidth: 3)
            } else {
                ctx.stroke(Path(ellipseIn: dot), with: .color(Palette.line), lineWidth: 1)
            }
            if showNumbers {
                ctx.draw(Text("\(f.number)").font(.system(size: 10 * ui, weight: .bold).monospacedDigit())
                    .foregroundStyle(f.selected ? Palette.speed : Palette.dim),
                         at: CGPoint(x: p.x, y: p.y + radius + 7 * ui))
            }
        }
    }

    private func tap(at point: CGPoint, map: PlanMap, status s: RemoteStatus, radius: CGFloat) {
        let hit = s.fixtures.min { a, b in
            dist(map.point(a.x, a.z), point) < dist(map.point(b.x, b.z), point)
        }
        guard let hit, dist(map.point(hit.x, hit.z), point) <= max(radius * 2, 22 * ui) else { return }
        Haptics.tap()
        link.select(number: hit.number, add: addMode)
    }

    /// Lasso: replaces the selection (or adds to it in Agregar mode), in plan order left to right.
    private func selectInside(_ rect: CGRect, map: PlanMap, status s: RemoteStatus) {
        let inside = s.fixtures.filter { rect.contains(map.point($0.x, $0.z)) }.sorted { $0.x < $1.x }
        guard !inside.isEmpty else { return }
        Haptics.tap()
        for (i, f) in inside.enumerated() {
            if addMode {
                if !f.selected { link.select(number: f.number, add: true) }
            } else {
                link.select(number: f.number, add: i > 0)
            }
        }
    }

    private func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}

// MARK: - Selection controls

/// Every control of the selected fixtures, grouped like Foton's inspector: Luz, Color, Haz, Posición (with an
/// XY pad), one column per stepped channel (gobos, color wheel…) and the remaining raw channels.
/// Sections fold sideways; the row scrolls horizontally (faders only take vertical drags).
struct SelectionPanel: View {
    @Environment(FotonLink.self) private var link
    @Environment(\.ui) private var ui
    @Binding var expanded: Bool
    /// Folded sections by name, "|"-separated (kept between launches).
    @AppStorage("collapsedGroups") private var collapsedList = ""

    var body: some View {
        let s = link.status
        VStack(alignment: .leading, spacing: 8 * ui) {
            HStack(spacing: 8 * ui) {
                Button {
                    Haptics.soft()
                    expanded.toggle()
                } label: {
                    Image(systemName: expanded ? "arrow.right.to.line" : "arrow.left.to.line")
                        .font(.system(size: 15 * ui, weight: .bold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 40 * ui, height: 40 * ui)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.well))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Mostrar la planta" : "Expandir los controles")
                VStack(alignment: .leading, spacing: 0) {
                    Text(s.selectionCount == 0 ? "Sin selección" : s.selectionTitle)
                        .font(.system(size: 17 * ui, weight: .bold, design: .rounded)).lineLimit(1)
                    Text(s.selectionCount == 0 ? (expanded ? "Abre la planta para elegir luminarias" : "Toca luminarias en la planta")
                         : "Los controles actúan sobre toda la selección")
                        .font(.caption2).foregroundStyle(Palette.dim).lineLimit(1)
                }
                Spacer(minLength: 0)
                if s.selectionCount > 0 {
                    PadButton(lit: false, tint: Palette.flash, onPress: { setNow("k:intensity", 1) }) { Text("FULL") }
                        .frame(width: 72 * ui)
                    PadButton(lit: false, tint: Palette.off, onPress: { setNow("k:intensity", 0) }) { Text("0") }
                        .frame(width: 56 * ui)
                }
            }
            .frame(height: 48 * ui)

            if s.selectionCount == 0 || s.params.isEmpty {
                Text("Elige una o varias luminarias para ver sus controles: dimmer, color, haz, posición, gobos y canales.")
                    .font(.callout).foregroundStyle(Palette.dim).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let collapsed = Set(collapsedList.split(separator: "|").map(String.init))
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(alignment: .top, spacing: 8 * ui) {
                        ForEach(groups(s.params), id: \.name) { group in
                            ParamGroup(name: group.name, params: group.params,
                                       collapsed: collapsed.contains(group.name)) { toggle(group.name, in: collapsed) }
                        }
                    }
                    .padding(.bottom, 8 * ui)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(8 * ui)
        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.background))
    }

    private func toggle(_ name: String, in collapsed: Set<String>) {
        Haptics.soft()
        var set = collapsed
        if set.contains(name) { set.remove(name) } else { set.insert(name) }
        withAnimation(.easeInOut(duration: 0.2)) { collapsedList = set.sorted().joined(separator: "|") }
    }

    private func setNow(_ id: String, _ v: Double) {
        link.setParam(id, v)
        link.releaseParam(id)
    }

    /// Groups in the order Foton sends them.
    private func groups(_ params: [RemoteStatus.Param]) -> [(name: String, params: [RemoteStatus.Param])] {
        var order: [String] = []
        var byGroup: [String: [RemoteStatus.Param]] = [:]
        for p in params where !p.id.isEmpty {
            if byGroup[p.group] == nil { order.append(p.group) }
            byGroup[p.group, default: []].append(p)
        }
        return order.map { ($0, byGroup[$0] ?? []) }
    }
}

struct ParamGroup: View {
    @Environment(FotonLink.self) private var link
    @Environment(\.ui) private var ui
    let name: String
    let params: [RemoteStatus.Param]
    let collapsed: Bool
    let toggle: () -> Void

    var body: some View {
        Group {
            if collapsed {
                // Folded: a narrow strip with the name running up; tap to open.
                Button(action: toggle) {
                    VStack(spacing: 8 * ui) {
                        Image(systemName: "chevron.right").font(.system(size: 12 * ui, weight: .bold))
                        Text(name.uppercased())
                            .font(.caption.bold()).lineLimit(1).fixedSize()
                            .rotationEffect(.degrees(-90))
                            .frame(width: 20 * ui, height: 140 * ui)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(params.contains(where: \.programmed) ? Palette.flash : Palette.dim)
                    .padding(.vertical, 10 * ui)
                    .frame(width: 40 * ui)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                VStack(alignment: .leading, spacing: 6 * ui) {
                    Button(action: toggle) {
                        HStack(spacing: 6 * ui) {
                            Text(name.uppercased()).font(.caption.bold()).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.left").font(.system(size: 11 * ui, weight: .bold))
                        }
                        .foregroundStyle(params.contains(where: \.programmed) ? Palette.flash : Palette.dim)
                        .frame(height: 22 * ui)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    content
                }
                .padding(8 * ui)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.panel))
    }

    @ViewBuilder private var content: some View {
        if let stepped = params.first, params.count == 1, !stepped.steps.isEmpty {
            StepColumn(param: stepped)
        } else {
            HStack(spacing: 6 * ui) {
                if params.contains(where: { $0.id == "pan" }), link.status.panSpan > 0 {
                    PositionPad()
                }
                ForEach(params, id: \.id) { p in
                    VStack(spacing: 4 * ui) {
                        Fader(value: p.value, tint: tint(p), label: { _ in p.display },
                              onChange: { link.setParam(p.id, $0) },
                              onRelease: { link.releaseParam(p.id) }, inScroll: true)
                        Text(p.label).font(.system(size: 11 * ui, weight: .semibold))
                            .foregroundStyle(p.programmed ? Palette.flash : Palette.dim)
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                    .frame(width: 62 * ui)
                }
            }
        }
    }

    private func tint(_ p: RemoteStatus.Param) -> Color {
        switch p.id {
        case "k:red": .red
        case "k:green": .green
        case "k:blue": .blue
        case "k:white": .white
        case "k:amber": Color(red: 1, green: 0.65, blue: 0)
        case "k:uv": .purple
        case "k:lime": Color(red: 0.7, green: 1, blue: 0.2)
        case "k:cyan": .cyan
        case "k:magenta": Color(red: 1, green: 0, blue: 1)
        case "k:yellow": .yellow
        case "pan", "tilt": .orange
        case "k:intensity": p.programmed ? Palette.flash : Palette.dim
        default: Palette.speed
        }
    }
}

/// Pan/tilt pad for the selected heads, like Foton's inspector pad: one dot per head (mirrored ones in cyan),
/// dragging moves them all by the drag keeping their spread, double tap puts them all at that point.
/// Pan runs left→right and tilt bottom→top over the widest head's range; the center lines are 0°.
/// The mirror toggles below make the left half of the selection move as a mirror image.
struct PositionPad: View {
    @Environment(FotonLink.self) private var link
    @Environment(\.ui) private var ui

    @State private var dragging = false
    @State private var previous = CGSize.zero

    var body: some View {
        let s = link.status
        VStack(spacing: 6 * ui) {
            GeometryReader { geo in
                let w = max(geo.size.width, 1), h = max(geo.size.height, 1)
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Palette.well)
                    Path { p in
                        for i in 1...3 {
                            let x = w * Double(i) / 4, y = h * Double(i) / 4
                            p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: h))
                            p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y))
                        }
                    }
                    .stroke(Palette.line, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    ForEach(Array(s.heads.enumerated()), id: \.offset) { _, head in
                        Circle()
                            .fill(head.mirrored ? Palette.chase : Color.orange)
                            .frame(width: 14 * ui, height: 14 * ui)
                            .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                            .position(x: (min(max(head.x, -1), 1) + 1) / 2 * w, y: (1 - (min(max(head.y, -1), 1) + 1) / 2) * h)
                    }
                    Text(readout(s))
                        .font(.system(size: 12 * ui, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Palette.dim)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(8 * ui)
                }
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(dragging ? Color.orange : Color.clear, lineWidth: 2))
                .overlay {
                    // Every direction moves the beams here, so the pad keeps its drags (scroll from elsewhere).
                    PanSurface(axis: .free,
                               onBegan: {
                                   dragging = true
                                   previous = .zero
                                   Haptics.soft()
                               },
                               onChanged: { t in
                                   let dx = (t.width - previous.width) / w * 2, dy = -(t.height - previous.height) / h * 2
                                   previous = t
                                   guard dx != 0 || dy != 0 else { return }
                                   link.send(.nudge(pan: dx * s.panSpan / 2, tilt: dy * s.tiltSpan / 2))
                               },
                               onEnded: { dragging = false },
                               onDoubleTap: { point, size in
                                   Haptics.tap()
                                   let x = point.x / max(size.width, 1) * 2 - 1, y = 1 - point.y / max(size.height, 1) * 2
                                   link.send(.position(pan: x * s.panSpan / 2, tilt: y * s.tiltSpan / 2))
                               })
                }
            }
            .aspectRatio(1, contentMode: .fit)

            HStack(spacing: 6 * ui) {
                mirrorChip("Espejo pan", on: s.mirrorPan) { link.send(.mirror(pan: !s.mirrorPan, tilt: s.mirrorTilt)) }
                mirrorChip("Espejo tilt", on: s.mirrorTilt) { link.send(.mirror(pan: s.mirrorPan, tilt: !s.mirrorTilt)) }
            }
            Text(caption(s))
                .font(.system(size: 10 * ui)).foregroundStyle(Palette.dim)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(width: 220 * ui)
    }

    private func readout(_ s: RemoteStatus) -> String {
        let pan = s.params.first { $0.id == "pan" }?.display ?? "", tilt = s.params.first { $0.id == "tilt" }?.display ?? ""
        return "\(pan) · \(tilt)"
    }

    private func caption(_ s: RemoteStatus) -> String {
        let mirrored = s.heads.filter(\.mirrored).count
        if (s.mirrorPan || s.mirrorTilt) && mirrored > 0 { return "\(mirrored)/\(s.heads.count) en espejo · doble toque: todas ahí" }
        return "arrastra: mueve · doble toque: todas ahí"
    }

    private func mirrorChip(_ title: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button {
            Haptics.soft()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12 * ui, weight: .bold, design: .rounded))
                .foregroundStyle(on ? Color.black : Palette.text)
                .frame(maxWidth: .infinity).frame(height: 32 * ui)
                .background(Capsule().fill(on ? Palette.chase : Palette.panel))
                .overlay(Capsule().stroke(on ? Palette.chase : Palette.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

/// Buttons for a stepped channel (gobo, color wheel, shutter…): the current step is lit.
struct StepColumn: View {
    @Environment(FotonLink.self) private var link
    @Environment(\.ui) private var ui
    let param: RemoteStatus.Param

    var body: some View {
        let dmx = Int((param.value * 255).rounded())
        let current = param.steps.last { $0.dmx <= dmx }
        ScrollView {
            VStack(spacing: 6 * ui) {
                ForEach(Array(param.steps.enumerated()), id: \.offset) { _, step in
                    TileButton(title: step.label.isEmpty ? "\(step.dmx)" : step.label, subtitle: "\(step.dmx)",
                               lit: step == current, tint: param.programmed ? Palette.flash : Palette.speed) {
                        link.setParam(param.id, Double(step.dmx) / 255)
                        link.releaseParam(param.id)
                    }
                }
            }
        }
        .frame(width: 130 * ui)
    }
}
