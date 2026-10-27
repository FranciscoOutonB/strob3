import AppKit
import FotonCore
import simd
import SwiftUI

enum PlanTool: String, CaseIterable {
    case move = "Mover"
    case aim = "Apuntar"
}

/// Top-down view of the stage. X is stage left→right, Z grows towards the audience (down on screen).
struct PlanView: View {
    @Environment(ShowController.self) private var controller
    @State private var tool: PlanTool = .aim
    @State private var drag: DragState?

    private struct DragState {
        var startWorld: SIMD2<Double>
        var startPositions: [UUID: Vec3]
    }

    var body: some View {
        // Redraw while the engine animates (effects, fades, followers).
        let _ = controller.liveRevision
        GeometryReader { geo in
            let map = PlanMapping(size: geo.size, show: controller.show)
            Canvas { ctx, _ in draw(ctx, map) }
                .background(Color(nsColor: .underPageBackgroundColor))
                .gesture(dragGesture(map))
                .overlay(alignment: .topLeading) {
                    Picker("Herramienta", selection: $tool) {
                        ForEach(PlanTool.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 180)
                    .padding(10)
                }
                .overlay(alignment: .bottomLeading) {
                    Text(tool == .aim ? "Arrastra para mover el objetivo; las seleccionadas pasan a seguirlo." :
                            "Arrastra luminarias para moverlas. ⇧ para añadir a la selección.")
                        .font(.caption).foregroundStyle(.secondary).padding(8)
                }
        }
    }

    // MARK: Drawing

    private func draw(_ ctx: GraphicsContext, _ map: PlanMapping) {
        let show = controller.show
        // Grid and stage outline
        var grid = Path()
        let halfW = show.stageWidth / 2 + 2, halfD = show.stageDepth / 2 + 2
        for x in stride(from: -halfW.rounded(.down), through: halfW, by: 1) {
            grid.move(to: map.point(x, -halfD)); grid.addLine(to: map.point(x, halfD))
        }
        for z in stride(from: -halfD.rounded(.down), through: halfD, by: 1) {
            grid.move(to: map.point(-halfW, z)); grid.addLine(to: map.point(halfW, z))
        }
        ctx.stroke(grid, with: .color(.secondary.opacity(0.15)), lineWidth: 0.5)
        let stage = CGRect(origin: map.point(-show.stageWidth / 2, -show.stageDepth / 2),
                           size: CGSize(width: show.stageWidth * map.scale, height: show.stageDepth * map.scale))
        ctx.stroke(Path(stage), with: .color(.secondary.opacity(0.6)), lineWidth: 1.5)
        ctx.draw(Text("PÚBLICO").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: stage.midX, y: stage.maxY + 12))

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

        // Effect path and target
        if show.effect != .none {
            var path = Path()
            for i in 0...120 {
                let o = show.effect.offset(time: Double(i) / 120, radius: show.effectRadius, speed: 1)
                let p = map.point(controller.effectCenter.x + o.x, controller.effectCenter.z + o.z)
                i == 0 ? path.move(to: p) : path.addLine(to: p)
            }
            ctx.stroke(path, with: .color(.orange.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
        let t = map.point(show.target.x, show.target.z)
        var cross = Path()
        cross.move(to: CGPoint(x: t.x - 10, y: t.y)); cross.addLine(to: CGPoint(x: t.x + 10, y: t.y))
        cross.move(to: CGPoint(x: t.x, y: t.y - 10)); cross.addLine(to: CGPoint(x: t.x, y: t.y + 10))
        ctx.stroke(cross, with: .color(.orange), lineWidth: 2)
        ctx.stroke(Path(ellipseIn: CGRect(x: t.x - 6, y: t.y - 6, width: 12, height: 12)), with: .color(.orange), lineWidth: 1.5)

        // Fixtures, with their selection order (what phasers use for spread)
        let order = Dictionary(uniqueKeysWithValues: controller.selectionOrder.enumerated().map { ($1, $0 + 1) })
        for f in live {
            let p = map.point(f.position.x, f.position.z)
            let selected = controller.selection.contains(f.id)
            let r: CGFloat = f.profile.isMovingHead ? 9 : 7
            let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            let shape = f.profile.isMovingHead ? Path(roundedRect: rect, cornerRadius: 3) : Path(ellipseIn: rect)
            ctx.fill(shape, with: .color(beamColor(f).opacity(0.25 + 0.75 * f.state[.intensity])))
            ctx.stroke(shape, with: .color(selected ? .accentColor : .primary.opacity(0.6)), lineWidth: selected ? 2.5 : 1)
            ctx.draw(Text(f.name).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: p.x, y: p.y + r + 8))
            if order.count > 1, let n = order[f.id] {
                ctx.draw(Text("\(n)").font(.caption.bold()).foregroundStyle(Color.accentColor),
                         at: CGPoint(x: p.x + r + 7, y: p.y - r - 5))
            }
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
                case .aim:
                    var target = controller.show.target
                    target.x = world.x
                    target.z = world.y
                    controller.setTarget(target)
                    if value.translation == .zero { controller.followSelected() }
                case .move:
                    if drag == nil { beginMove(at: value.startLocation, map) }
                    guard let drag else { return }
                    let delta = world - drag.startWorld
                    for (id, start) in drag.startPositions {
                        controller.update(id) { $0.position = Vec3(start.x + delta.x, start.y, start.z + delta.y) }
                    }
                }
            }
            .onEnded { _ in drag = nil }
    }

    private func beginMove(at location: CGPoint, _ map: PlanMapping) {
        let hit = controller.show.fixtures.last { f in
            let p = map.point(f.position.x, f.position.z)
            return hypot(p.x - location.x, p.y - location.y) < 12
        }
        let shift = NSEvent.modifierFlags.contains(.shift)
        guard let hit else {
            if !shift { controller.selection = [] }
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

/// World (x, z) meters ↔ view points.
struct PlanMapping {
    let scale: Double
    let center: CGPoint

    init(size: CGSize, show: Show) {
        let w = show.stageWidth + 4, d = show.stageDepth + 4
        scale = max(min(size.width / w, size.height / d), 1)
        center = CGPoint(x: size.width / 2, y: size.height / 2)
    }

    func point(_ x: Double, _ z: Double) -> CGPoint {
        CGPoint(x: center.x + x * scale, y: center.y + z * scale)
    }

    func world(_ p: CGPoint) -> SIMD2<Double> {
        SIMD2((p.x - center.x) / scale, (p.y - center.y) / scale)
    }
}
