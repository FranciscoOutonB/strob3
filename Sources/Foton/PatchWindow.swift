import AppKit
import FotonCore
import SwiftUI

/// Patch editor: the 512 channels of a universe as a matrix, each fixture a run of cells you can drag.
struct PatchWindow: View {
    @Environment(ShowController.self) private var controller
    @State private var universe = 1

    var body: some View {
        NavigationSplitView {
            PatchFixtureList(universe: $universe)
                .navigationSplitViewColumnWidth(min: 230, ideal: 260)
        } detail: {
            VStack(spacing: 0) {
                UniverseTabs(universe: $universe)
                Divider()
                UniverseMatrix(universe: universe)
                Divider()
                PatchStatusBar(universe: universe)
            }
        }
        .navigationTitle("Patch")
    }
}

/// Stable color per fixture type, so the same model reads the same everywhere.
func patchColor(for profile: FixtureProfile) -> Color {
    var hash: UInt32 = 5381
    for byte in profile.id.utf8 { hash = (hash &* 33) &+ UInt32(byte) }
    return Color(hue: Double(hash % 360) / 360, saturation: 0.55, brightness: 0.85)
}

private struct UniverseTabs: View {
    @Environment(ShowController.self) private var controller
    @Binding var universe: Int

    var body: some View {
        let fixtures = controller.show.fixtures
        let used = Set(fixtures.map(\.universe)).union([universe]).sorted()
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(used, id: \.self) { u in
                        let channels = fixtures.filter { $0.universe == u }.reduce(0) { $0 + $1.footprint }
                        Button { universe = u } label: {
                            VStack(spacing: 1) {
                                Text("Universo \(u)").font(.callout.bold())
                                Text("\(channels)/512").font(.caption2.monospacedDigit())
                                    .foregroundStyle(channels > 512 ? Color.red : .secondary)
                            }
                            .frame(minWidth: 84)
                        }
                        .buttonStyle(.bordered)
                        .tint(u == universe ? .accentColor : nil)
                    }
                }
            }
            Button { universe = (used.max() ?? 0) + 1 } label: { Label("Universo", systemImage: "plus") }
                .help("Ver el siguiente universo libre")
        }
        .padding(8)
    }
}

/// The matrix. Drag a fixture (or the selection) to move it; drop fixtures from the list to patch them here.
private struct UniverseMatrix: View {
    @Environment(ShowController.self) private var controller
    let universe: Int
    @State private var drag: Drag?
    @State private var dropCell: Int?

    private struct Drag {
        var startCell: Int
        var deltaCells = 0
        /// Original addresses of the fixtures being moved.
        var origins: [UUID: Int]
    }

    var body: some View {
        GeometryReader { geo in
            let layout = MatrixLayout(size: geo.size)
            let fixtures = controller.show.fixtures.filter { $0.universe == universe }
            Canvas { ctx, _ in draw(ctx, layout, fixtures) }
                .contentShape(Rectangle())
                .gesture(dragGesture(layout, fixtures))
                .dropDestination(for: String.self) { items, location in
                    dropCell = nil
                    let ids = items.compactMap(UUID.init(uuidString:))
                    guard let first = ids.first, let cell = layout.cell(at: location) else { return false }
                    // Dragging one selected fixture brings the whole selection, in selection order.
                    let moving = controller.selection.contains(first) ? controller.selectionOrder : ids
                    controller.patchSequentially(moving, universe: universe, from: cell)
                    return true
                } isTargeted: { targeted in
                    if !targeted { dropCell = nil }
                }
                .onContinuousHover { phase in
                    if case .active(let p) = phase, drag == nil { dropCell = layout.cell(at: p) } else { dropCell = nil }
                }
        }
        .padding(8)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    // MARK: Drawing

    private func draw(_ ctx: GraphicsContext, _ layout: MatrixLayout, _ fixtures: [Fixture]) {
        // Empty cells with their address
        for address in 1...512 {
            let r = layout.rect(address).insetBy(dx: 1, dy: 1)
            ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(.secondary.opacity(0.08)))
            ctx.draw(Text("\(address)").font(.system(size: max(7, min(10, layout.cellHeight * 0.28))))
                        .foregroundStyle(.tertiary),
                     at: CGPoint(x: r.minX + 3, y: r.minY + 2), anchor: .topLeading)
        }

        // Where fixtures sit (moved ones at their preview address)
        let placed = fixtures.map { f -> (Fixture, Int) in
            guard let drag, let origin = drag.origins[f.id] else { return (f, f.address) }
            return (f, clamp(origin + drag.deltaCells, f))
        }
        var owners = [Int](repeating: 0, count: 513)
        for (f, address) in placed {
            for a in address..<min(address + f.footprint, 513) { owners[a] += 1 }
        }

        for (f, address) in placed {
            let color = patchColor(for: f.profile)
            let selected = controller.selection.contains(f.id)
            let moving = drag?.origins[f.id] != nil
            for (offset, channel) in f.mode.channels.enumerated() {
                let a = address + offset
                guard a <= 512 else { break }
                let r = layout.rect(a).insetBy(dx: 1, dy: 1)
                let clash = owners[a] > 1
                ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(clash ? .red.opacity(0.75) : color.opacity(moving ? 0.55 : 0.85)))
                if layout.cellWidth > 34 {
                    ctx.draw(Text(String(channel.name.prefix(Int(layout.cellWidth / 6))))
                                .font(.system(size: 8)).foregroundStyle(.black.opacity(0.7)),
                             at: CGPoint(x: r.midX, y: r.maxY - 3), anchor: .bottom)
                }
            }
            // Outline each row segment of the fixture and label the first one.
            for (i, segment) in layout.segments(from: address, count: min(f.footprint, 513 - address)).enumerated() {
                ctx.stroke(Path(roundedRect: segment.insetBy(dx: 1, dy: 1), cornerRadius: 4),
                           with: .color(selected ? .accentColor : .black.opacity(0.35)), lineWidth: selected ? 2.5 : 1)
                if i == 0 {
                    ctx.draw(Text("\(f.name)").font(.system(size: 10, weight: .semibold)).foregroundStyle(.black),
                             at: CGPoint(x: segment.minX + 4, y: segment.midY - 1), anchor: .leading)
                }
            }
        }

        if let dropCell, drag == nil {
            let r = layout.rect(dropCell).insetBy(dx: 1, dy: 1)
            ctx.stroke(Path(roundedRect: r, cornerRadius: 3), with: .color(.accentColor.opacity(0.6)), lineWidth: 1.5)
        }
    }

    private func clamp(_ address: Int, _ f: Fixture) -> Int {
        min(max(1, address), max(1, 513 - f.footprint))
    }

    // MARK: Interaction

    private func dragGesture(_ layout: MatrixLayout, _ fixtures: [Fixture]) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if drag == nil {
                    guard let cell = layout.cell(at: value.startLocation) else { return }
                    let hit = fixtures.last { cell >= $0.address && cell <= $0.lastAddress }
                    let shift = NSEvent.modifierFlags.contains(.shift)
                    guard let hit else {
                        if !shift { controller.selection = [] }
                        drag = Drag(startCell: cell, origins: [:])
                        return
                    }
                    if shift {
                        controller.selection.formSymmetricDifference([hit.id])
                    } else if !controller.selection.contains(hit.id) {
                        controller.selection = [hit.id]
                    }
                    let moving = fixtures.filter { controller.selection.contains($0.id) }
                    drag = Drag(startCell: cell, origins: Dictionary(uniqueKeysWithValues: moving.map { ($0.id, $0.address) }))
                }
                guard let cell = layout.cell(at: value.location, clamped: true) else { return }
                drag?.deltaCells = cell - (drag?.startCell ?? cell)
            }
            .onEnded { _ in
                defer { drag = nil }
                guard let drag, drag.deltaCells != 0, !drag.origins.isEmpty else { return }
                var moves: [UUID: (universe: Int, address: Int)] = [:]
                for f in fixtures {
                    guard let origin = drag.origins[f.id] else { continue }
                    moves[f.id] = (universe, clamp(origin + drag.deltaCells, f))
                }
                controller.repatch(moves)
            }
    }
}

/// 512 cells in 32 (or 16 when narrow) columns.
private struct MatrixLayout {
    let columns: Int
    let cellWidth: CGFloat
    let cellHeight: CGFloat

    init(size: CGSize) {
        columns = size.width >= 900 ? 32 : 16
        let rows = CGFloat(512 / columns)
        cellWidth = size.width / CGFloat(columns)
        cellHeight = max(18, min(size.height / rows, cellWidth * 1.1))
    }

    func rect(_ address: Int) -> CGRect {
        let i = address - 1
        return CGRect(x: CGFloat(i % columns) * cellWidth, y: CGFloat(i / columns) * cellHeight,
                      width: cellWidth, height: cellHeight)
    }

    func cell(at p: CGPoint, clamped: Bool = false) -> Int? {
        var col = Int(p.x / cellWidth), row = Int(p.y / cellHeight)
        let rows = 512 / columns
        if clamped {
            col = min(max(col, 0), columns - 1)
            row = min(max(row, 0), rows - 1)
        }
        guard (0..<columns).contains(col), (0..<rows).contains(row) else { return nil }
        return row * columns + col + 1
    }

    /// One rectangle per row a run of `count` channels covers.
    func segments(from address: Int, count: Int) -> [CGRect] {
        guard count > 0 else { return [] }
        var result: [CGRect] = []
        var a = address
        let end = address + count - 1
        while a <= end {
            let rowEnd = ((a - 1) / columns + 1) * columns
            let last = min(end, rowEnd)
            result.append(rect(a).union(rect(last)))
            a = last + 1
        }
        return result
    }
}

private struct PatchStatusBar: View {
    @Environment(ShowController.self) private var controller
    let universe: Int
    @State private var message: String?

    var body: some View {
        let fixtures = controller.show.fixtures.filter { $0.universe == universe }
        let used = fixtures.reduce(0) { $0 + $1.footprint }
        let conflicts = controller.show.addressConflicts().intersection(fixtures.map(\.id))
        HStack(spacing: 12) {
            Text("\(fixtures.count) luminarias · \(used) de 512 canales")
            if !conflicts.isEmpty {
                Label("\(conflicts.count) se solapan", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            if let message { Text(message).foregroundStyle(.secondary) }
            Spacer()
            Text("Arrastra bloques para moverlos · ⇧ para sumar a la selección · suelta desde la lista para cambiar de universo")
                .font(.caption).foregroundStyle(.secondary)
            Button("Auto-patch selección aquí") {
                message = controller.autoPatchSelection(universe: universe)
                    ? nil : "No hay espacio continuo para la selección en el universo \(universe)"
            }
            .disabled(controller.selection.isEmpty)
            .help("Coloca la selección, en orden, en el primer hueco libre de este universo")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

/// All fixtures, draggable onto the matrix. Clicking one jumps to its universe.
private struct PatchFixtureList: View {
    @Environment(ShowController.self) private var controller
    @Binding var universe: Int

    var body: some View {
        @Bindable var controller = controller
        let conflicts = controller.show.addressConflicts()
        List(selection: $controller.selection) {
            ForEach(Array(controller.show.fixtures.enumerated()), id: \.element.id) { number, f in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 3).fill(patchColor(for: f.profile)).frame(width: 10, height: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(number + 1)  \(f.name)").lineLimit(1)
                        Text("\(f.mode.name) · \(f.footprint) ch").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(f.universe).\(f.address)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(conflicts.contains(f.id) ? .red : .secondary)
                }
                .tag(f.id)
                .draggable(f.id.uuidString)
                .onTapGesture(count: 2) { universe = f.universe }
            }
        }
        .safeAreaInset(edge: .top) {
            Text("Arrastra a la matriz para patchear. Doble clic para ir a su universo.")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.top, 6)
        }
        .onChange(of: controller.selectionOrder.first) { _, id in
            // Follow the selection to its universe when it was made elsewhere.
            if let id, let f = controller.show.fixtures.first(where: { $0.id == id }),
               !controller.show.fixtures.contains(where: { $0.universe == universe && controller.selection.contains($0.id) }) {
                universe = f.universe
            }
        }
    }
}
