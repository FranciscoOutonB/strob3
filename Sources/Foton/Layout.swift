import AppKit
import SwiftUI

/// Anything that can be shown in a cell of the workspace: the stage views (previs, patch, DMX) and the panels.
/// Design (everything) or Show (only what you operate with). Each remembers its own layout.
enum WorkMode: String {
    case design, show

    var title: String { self == .show ? "Show" : "Diseño" }
    var layoutKey: String { self == .show ? "layout.show" : "layout" }
}

enum PaneKind: String, Codable, CaseIterable {
    case plan, scene, patch, monitor
    case groups, faders, color, cues, presets, phasers, patterns, follows, position, executors, fx, audio, djlink

    static let stages: [PaneKind] = [.plan, .scene, .patch, .monitor]
    static let panels: [PaneKind] = allCases.filter { !$0.isStage }

    var isStage: Bool { Self.stages.contains(self) }

    var title: String {
        switch self {
        case .plan: "Planta"
        case .scene: "3D"
        case .patch: "Patch"
        case .monitor: "DMX"
        case .groups: "Grupos"
        case .faders: "Faders"
        case .color: "Color"
        case .cues: "Cues"
        case .presets: "Presets"
        case .phasers: "Phasers"
        case .executors: "Executors"
        case .fx: "FX en vivo"
        case .audio: "Audio reactivo"
        case .follows: "Seguimientos"
        case .position: "Posición"
        case .patterns: "Patrones"
        case .djlink: "DJ Link"
        }
    }

    var icon: String {
        switch self {
        case .plan: "square.grid.3x3.topleft.filled"
        case .scene: "cube"
        case .patch: "tablecells"
        case .monitor: "number.square"
        case .groups: "circle.grid.3x3.fill"
        case .faders: "slider.vertical.3"
        case .color: "paintpalette"
        case .cues: "list.number"
        case .presets: "square.grid.3x2"
        case .phasers: "waveform.path"
        case .executors: "slider.horizontal.below.square.filled.and.square"
        case .fx: "bolt.fill"
        case .audio: "waveform.and.magnifyingglass"
        case .follows: "scope"
        case .position: "move.3d"
        case .patterns: "square.grid.3x3.fill"
        case .djlink: "opticaldiscdrive"
        }
    }

    /// Default height of a new drawer showing this view.
    var defaultHeight: Double { isStage ? 420 : 260 }
}

struct LayoutCell: Codable, Hashable, Identifiable {
    var id = UUID()
    var kind: PaneKind
}

/// One drawer of the workspace: a row of cells side by side, with its own height.
struct LayoutRow: Codable, Hashable, Identifiable {
    var id = UUID()
    var height: Double
    var cells: [LayoutCell]

    init(_ kinds: [PaneKind], height: Double? = nil) {
        cells = kinds.map { LayoutCell(kind: $0) }
        self.height = height ?? kinds.map(\.defaultHeight).max() ?? 260
    }

    static let minHeight = 120.0
}

enum MoveDirection { case left, right, up, down }

/// Rows of drawers stacked vertically. When they don't fit, the whole workspace scrolls;
/// when there's room left, the last drawer takes it.
struct WorkspaceView: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        let all = controller.layout
        let pinned = controller.pinFirstRow ? all.first : nil
        let rows = pinned == nil ? all : Array(all.dropFirst())
        VStack(spacing: 0) {
            if let pinned {
                // Alone it takes the whole height; otherwise it keeps its own and the rest scroll below.
                if rows.isEmpty {
                    GeometryReader { geo in
                        LayoutRowView(row: pinned, height: geo.size.height - RowResizeHandle.thickness)
                    }
                } else {
                    LayoutRowView(row: pinned, height: pinned.height)
                }
            }
            if !rows.isEmpty || pinned == nil {
                GeometryReader { geo in
                    let total = rows.reduce(0) { $0 + $1.height + RowResizeHandle.thickness }
                    let extra = max(0, geo.size.height - total)
                    ScrollView(.vertical) {
                        VStack(spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                let height = row.height + (index == rows.count - 1 ? extra : 0)
                                LayoutRowView(row: row, height: height)
                            }
                        }
                    }
                    .overlay {
                        if all.isEmpty {
                            ContentUnavailableView {
                                Label("Sin vistas", systemImage: "rectangle.split.3x1")
                            } description: {
                                Text("Abre una vista desde la barra superior.")
                            } actions: {
                                Button("Añadir planta") { controller.setStage(.plan) }
                            }
                        }
                    }
                }
            }
        }
    }
}

struct LayoutRowView: View {
    let row: LayoutRow
    let height: Double

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                ForEach(row.cells) { cell in
                    PaneCellView(row: row, cell: cell)
                        .frame(minWidth: 220, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: max(height, LayoutRow.minHeight))
            RowResizeHandle(row: row, height: height)
        }
    }
}

/// Bar under each drawer: drag it to change the drawer's height.
struct RowResizeHandle: View {
    static let thickness = 7.0
    @Environment(ShowController.self) private var controller
    let row: LayoutRow
    let height: Double
    @State private var startHeight: Double?
    @State private var hovering = false

    var body: some View {
        ZStack {
            Rectangle().fill(.separator).frame(height: 1)
            Capsule().fill(.tertiary).frame(width: 36, height: 3).opacity(hovering || startHeight != nil ? 1 : 0)
        }
        .frame(height: Self.thickness)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = startHeight ?? height
                    startHeight = start
                    controller.setRowHeight(row.id, start + value.translation.height)
                }
                .onEnded { _ in startHeight = nil }
        )
        .help("Arrastra para cambiar la altura del cajón")
    }
}

/// A cell: a title strip to choose what it shows, split it or move it, then the view itself.
struct PaneCellView: View {
    @Environment(ShowController.self) private var controller
    let row: LayoutRow
    let cell: LayoutCell

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                switch cell.kind {
                case .plan: PlanView()
                case .scene: Stage3DView(controller: controller, cellID: cell.id)
                case .patch: PatchMatrixView()
                case .monitor: DMXMonitorView()
                case .groups: ScrollView { GroupPool(large: true) }
                case .faders: InspectorView()
                case .color: ColorPanel()
                case .cues: CueSheetPanel()
                case .presets: PresetPanel()
                case .phasers: PhaserPanel()
                case .executors: PlaybackPanel()
                case .fx: LiveFXPanel()
                case .audio: AudioReactivePanel()
                case .follows: FollowPanel()
                case .position: PositionPanel()
                case .patterns: PatternPanel()
                case .djlink: DJLinkPanel()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Menu {
                Picker("Mostrar", selection: Binding(get: { cell.kind }, set: { controller.setKind(cell.id, $0) })) {
                    Section("Escenario") {
                        ForEach(PaneKind.stages, id: \.self) { Label($0.title, systemImage: $0.icon).tag($0) }
                    }
                    Section("Paneles") {
                        ForEach(PaneKind.panels, id: \.self) { Label($0.title, systemImage: $0.icon).tag($0) }
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label(cell.kind.title, systemImage: cell.kind.icon)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Elegir qué muestra esta celda")
            Spacer()
            if controller.layout.first?.id == row.id, row.cells.first?.id == cell.id {
                Button { controller.pinFirstRow.toggle() } label: {
                    Image(systemName: controller.pinFirstRow ? "pin.fill" : "pin")
                        .frame(width: 20, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(controller.pinFirstRow ? Color.accentColor : .secondary)
                .help(controller.pinFirstRow ? "Soltar el cajón: vuelve a hacer scroll con los demás"
                                             : "Fijar este cajón arriba: los demás hacen scroll debajo")
            }
            stripButton("rectangle.split.2x1", "Dividir en columnas: añade una celda a la derecha") {
                controller.splitColumn(after: cell.id)
            }
            stripButton("rectangle.split.1x2", "Añadir un cajón debajo") {
                controller.addRow(after: row.id)
            }
            Menu {
                Button("Mover a la izquierda") { controller.moveCell(cell.id, .left) }
                Button("Mover a la derecha") { controller.moveCell(cell.id, .right) }
                Divider()
                Button("Mover al cajón de arriba") { controller.moveCell(cell.id, .up) }
                Button("Mover al cajón de abajo") { controller.moveCell(cell.id, .down) }
                Divider()
                Button("Restablecer distribución") { controller.resetLayout() }
            } label: {
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Mover esta celda")
            stripButton("xmark", "Cerrar esta celda") { controller.closeCell(cell.id) }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(.bar)
    }

    private func stripButton(_ icon: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 20, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}
