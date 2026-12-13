import AppKit
import FotonCore
import SwiftUI

/// Bottom console for the selected fixtures: vertical faders plus patch and placement.
struct InspectorView: View {
    @Environment(ShowController.self) private var controller

    static let height: CGFloat = 240

    var body: some View {
        let selected = controller.selectedFixtures
        Group {
            if let first = selected.first {
                HStack(alignment: .top, spacing: 0) {
                    InfoColumn(first: first, count: selected.count)
                        .frame(width: 190)
                        .padding(12)
                    Divider()
                    VStack(spacing: 0) {
                        if controller.selectedCellCount > 1 {
                            CellSelector(count: controller.selectedCellCount)
                                .padding(.horizontal, 12)
                                .padding(.top, 8)
                        }
                        ScrollView(.horizontal) {
                            FaderBank(first: first)
                                .padding(12)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    // Patch and placement are design work: not in Show mode.
                    if controller.workMode == .design {
                        Divider()
                        Form { PlacementSection(first: first, single: selected.count == 1) }
                            .formStyle(.grouped)
                            .frame(width: 330)
                    }
                }
            } else {
                ContentUnavailableView("Sin selección", systemImage: "slider.vertical.3",
                                       description: Text("Selecciona luminarias en el patch, en la planta o con un grupo."))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(minHeight: 150, idealHeight: Self.height, maxHeight: .infinity)
        .background(.background)
    }
}

/// Patch/placement binding: reads the first selected fixture and writes to all of them.
@MainActor
private func selectedBinding<T>(_ controller: ShowController, _ first: Fixture,
                                get: @escaping (Fixture) -> T, set: @escaping (inout Fixture, T) -> Void) -> Binding<T> {
    Binding(
        get: { controller.show.fixtures.first { $0.id == first.id }.map(get) ?? get(first) },
        set: { value in controller.updateSelected { set(&$0, value) } }
    )
}

/// Light binding: reads playback + programmer of the first selected fixture, writes to the programmer.
@MainActor
private func programBinding<T>(_ controller: ShowController, _ first: Fixture,
                               get: @escaping (Fixture) -> T, set: @escaping (inout ProgrammerValues, T) -> Void) -> Binding<T> {
    Binding(
        get: { controller.programmedFixture(first.id).map(get) ?? get(first) },
        set: { value in controller.program { p, _ in set(&p, value) } }
    )
}

// MARK: - Fader

/// Fine mode for dragging faders and pads: ⇧ (or ⌥) held while dragging moves 10× less.
enum FineMode {
    static let factor = 0.1
    /// Current drag scale from the keyboard modifiers.
    static var scale: Double {
        let flags = NSEvent.modifierFlags
        return flags.contains(.shift) || flags.contains(.option) ? factor : 1
    }
}

/// Console-style vertical fader. Dragging is relative, so clicking never makes the value jump;
/// ⇧ while dragging is fine (10× more resolution), and can be pressed or released mid-drag.
struct VerticalFader<Accessory: View>: View {
    let label: String
    @Binding var value: Double // 0…1
    let display: String
    var tint: Color = .accentColor
    /// Value lives in the programmer (shown highlighted, like a console).
    var programmed = false
    @ViewBuilder var accessory: () -> Accessory
    /// Last drag translation seen, so each move adds its own (possibly fine) delta.
    @State private var lastDrag: CGFloat?

    private let knobHeight: CGFloat = 14

    var body: some View {
        VStack(spacing: 4) {
            Text(display)
                .font(.caption.monospacedDigit())
                .foregroundStyle(programmed ? Color.orange : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            GeometryReader { geo in
                let travel = max(geo.size.height - knobHeight, 1)
                ZStack(alignment: .bottom) {
                    Capsule().fill(.quaternary).frame(width: 6)
                    Capsule().fill(tint.opacity(0.85)).frame(width: 6, height: max(travel * value + knobHeight / 2, 0))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(nsColor: .controlColor))
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(.secondary.opacity(0.6), lineWidth: 0.5))
                        .overlay(Rectangle().fill(.secondary).frame(height: 1))
                        .shadow(radius: 1, y: 1)
                        .frame(width: 32, height: knobHeight)
                        .offset(y: -travel * value)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            let previous = lastDrag ?? 0
                            lastDrag = g.translation.height
                            let delta = (g.translation.height - previous) / travel * FineMode.scale
                            if delta != 0 { value = min(max(value - delta, 0), 1) }
                        }
                        .onEnded { _ in lastDrag = nil }
                )
            }
            Text(label)
                .font(.caption2)
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
            accessory()
        }
        .frame(width: 54)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(display)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + 0.05, 1)
            case .decrement: value = max(value - 0.05, 0)
            @unknown default: break
            }
        }
    }
}

extension VerticalFader where Accessory == EmptyView {
    init(label: String, value: Binding<Double>, display: String, tint: Color = .accentColor, programmed: Bool = false) {
        self.init(label: label, value: value, display: display, tint: tint, programmed: programmed) { EmptyView() }
    }
}

private struct FaderGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 4) { content() }
        }
        .padding(.trailing, 10)
        .overlay(alignment: .trailing) { Divider() }
    }
}

// MARK: - Fader bank

private struct FaderBank: View {
    @Environment(ShowController.self) private var controller
    let first: Fixture

    private static let colorKinds: [ChannelKind] = [.red, .green, .blue, .white, .amber, .uv, .lime, .cyan, .magenta, .yellow]
    private static let beamKinds: [ChannelKind] = [.zoom, .focus, .iris]

    var body: some View {
        let mode = first.mode
        let colors = Self.colorKinds.filter(mode.has)
        let beam = Self.beamKinds.filter(mode.has)
        let raw = mode.channels.filter { !$0.kind.isContinuous && $0.fineLevel == 0 }
        let stepped = raw.filter(StepPicker.usesSteps)
        let plain = raw.filter { !StepPicker.usesSteps($0) }

        HStack(alignment: .top, spacing: 10) {
            FaderGroup(title: "Luz") {
                level(.intensity, "Dimmer", tint: .yellow)
            }
            if !colors.isEmpty {
                FaderGroup(title: "Color") {
                    ForEach(colors, id: \.self) { level($0, $0.label, tint: tint(for: $0)) }
                }
            }
            if !beam.isEmpty {
                FaderGroup(title: "Haz") {
                    ForEach(beam, id: \.self) { level($0, $0.label) }
                }
            }
            if first.profile.isMovingHead {
                FaderGroup(title: "Posición") {
                    angle(.pan, range: first.profile.panRange, get: { $0.state.pan }, set: { $0.pan = $1 })
                    angle(.tilt, range: first.profile.tiltRange, get: { $0.state.tilt }, set: { $0.tilt = $1 })
                    VStack(spacing: 4) {
                        SelectionXYPad().frame(width: 150, height: 150)
                        MirrorToggles(compact: true)
                    }
                }
            }
            ForEach(stepped, id: \.name) { channel in
                FaderGroup(title: channel.name) { stepPicker(channel) }
            }
            if !plain.isEmpty {
                FaderGroup(title: "Canales") {
                    ForEach(plain, id: \.name) { rawFader($0) }
                }
            }
        }
    }

    private var programmed: ProgrammerValues { controller.programmerValues(first.id) }

    private func level(_ kind: ChannelKind, _ label: String, tint: Color = .accentColor) -> some View {
        let binding = programBinding(controller, first, get: { $0.state[kind] }, set: { $0.values[kind] = $1 })
        return VerticalFader(label: label, value: binding, display: "\(Int((binding.wrappedValue * 100).rounded()))%",
                             tint: tint, programmed: programmed.touches(kind))
    }

    private func angle(_ kind: ChannelKind, range: Double, get: @escaping (Fixture) -> Double,
                       set: @escaping (inout ProgrammerValues, Double) -> Void) -> some View {
        let span = max(range, 0.001)
        let binding = programBinding(controller, first,
                                     get: { (get($0) + span / 2) / span },
                                     set: { p, v in
                                         // Freeze the other axis where it is so the head doesn't jump.
                                         if let shown = controller.programmedFixture(first.id) {
                                             if p.pan == nil { p.pan = shown.state.pan }
                                             if p.tilt == nil { p.tilt = shown.state.tilt }
                                         }
                                         p.follow = Follow.none
                                         set(&p, v * span - span / 2)
                                     })
        let degrees = binding.wrappedValue * span - span / 2
        return VerticalFader(label: kind.label, value: binding, display: "\(Int(degrees.rounded()))°", tint: .orange,
                             programmed: programmed.touches(kind))
    }

    private func stepPicker(_ channel: ChannelDefinition) -> some View {
        let binding = programBinding(controller, first,
                                     get: { $0.state.raw[channel.name] ?? channel.defaultValue },
                                     set: { $0.raw[channel.name] = min(max($1, 0), 255) })
        return StepPicker(channel: channel, dmx: binding, programmed: programmed.raw[channel.name] != nil)
    }

    private func rawFader(_ channel: ChannelDefinition) -> some View {
        let binding = programBinding(controller, first,
                                     get: { Double($0.state.raw[channel.name] ?? channel.defaultValue) / 255 },
                                     set: { $0.raw[channel.name] = Int(($1 * 255).rounded()) })
        let dmx = Int((binding.wrappedValue * 255).rounded())
        // Channels with steps get buttons (StepPicker); these are plain 0–255.
        return VerticalFader(label: channel.name, value: binding, display: "\(dmx)", tint: .gray,
                             programmed: programmed.raw[channel.name] != nil) {
            Text(" ").font(.caption2)
        }
    }

    private func tint(for kind: ChannelKind) -> Color {
        switch kind {
        case .red: .red
        case .green: .green
        case .blue: .blue
        case .white: .white
        case .amber: Color(red: 1, green: 0.65, blue: 0)
        case .uv: .purple
        case .lime: Color(red: 0.7, green: 1, blue: 0.2)
        case .coolWhite: Color(red: 0.85, green: 0.92, blue: 1)
        case .warmWhite: Color(red: 1, green: 0.8, blue: 0.55)
        case .cyan: .cyan
        case .magenta: Color(red: 1, green: 0, blue: 1)
        case .yellow: .yellow
        default: .accentColor
        }
    }
}

// MARK: - Side columns

private struct InfoColumn: View {
    @Environment(ShowController.self) private var controller
    let first: Fixture
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(count == 1 ? first.name : "\(count) luminarias").font(.headline).lineLimit(1)
                Text("\(first.profile.manufacturer) \(first.profile.name) · \(first.mode.name)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if first.mode.has(.red) || first.mode.has(.cyan) {
                HStack {
                    Text("Color")
                    Button { controller.showPane(.color) } label: {
                        RoundedRectangle(cornerRadius: 4).fill(colorBinding.wrappedValue)
                            .frame(width: 44, height: 20)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary.opacity(0.5)))
                    }
                    .buttonStyle(.plain)
                    .help("Abrir el panel de color (⇧⌘C)")
                }
            }
            HStack(spacing: 4) {
                Button("Full") { controller.program { p, _ in p.values[.intensity] = 1 } }
                Button("Off") { controller.program { p, _ in p.values[.intensity] = 0 } }
                Button("Blanco") { controller.program { p, _ in for k in [ChannelKind.red, .green, .blue] { p.values[k] = 1 } } }
            }
            .controlSize(.small)
            if first.profile.isMovingHead {
                Picker("Sigue", selection: Binding<UUID?>(
                    get: { controller.programmedFixture(first.id)?.follow.markerID },
                    set: { id in
                        if let id { controller.followSelected(id) } else { controller.stopFollowingSelected() }
                    })) {
                    Text("Nada (fija)").tag(UUID?.none)
                    ForEach(controller.show.markers) { m in Text(m.name).tag(Optional(m.id)) }
                }
                HStack(spacing: 4) {
                    Button("Apuntar") {
                        if let m = controller.activeMarker {
                            controller.aimSelected(at: controller.markerPositions[m.id] ?? m.spatial.center)
                        }
                    }
                    .help("Apunta una vez al marcador activo")
                    Button("Home") { controller.program { p, _ in p.pan = 0; p.tilt = 0; p.follow = Follow.none } }
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: {
                let s = controller.programmedFixture(first.id)?.state ?? first.state
                return Color(red: s[.red], green: s[.green], blue: s[.blue])
            },
            set: { color in
                guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
                controller.program { p, f in
                    if f.mode.has(.red) {
                        p.values[.red] = c.redComponent
                        p.values[.green] = c.greenComponent
                        p.values[.blue] = c.blueComponent
                    }
                    if f.mode.has(.cyan) { // subtractive mixing
                        p.values[.cyan] = 1 - c.redComponent
                        p.values[.magenta] = 1 - c.greenComponent
                        p.values[.yellow] = 1 - c.blueComponent
                    }
                }
            }
        )
    }
}

private struct PlacementSection: View {
    @Environment(ShowController.self) private var controller
    let first: Fixture
    let single: Bool

    var body: some View {
        Section("Patch y ubicación") {
            if single {
                let duplicates = controller.show.duplicateFixtureNumbers
                LabeledContent("Número") {
                    HStack {
                        TextField("", value: selectedBinding(controller, first, get: \.number, set: { $0.number = max(1, $1) }),
                                  format: .number.grouping(.never))
                            .frame(width: 60)
                        if duplicates.contains(first.number) {
                            Label("repetido", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        }
                    }
                }
                .help("Número para la línea de comandos (p. ej. 101 thru 104)")
                TextField("Nombre", text: selectedBinding(controller, first, get: \.name, set: { $0.name = $1 }))
                Picker("Modo", selection: selectedBinding(controller, first, get: \.modeIndex, set: { $0.modeIndex = $1 })) {
                    ForEach(first.profile.modes.indices, id: \.self) { i in
                        Text("\(first.profile.modes[i].name) (\(first.profile.modes[i].channels.count) ch)").tag(i)
                    }
                }
                Stepper("Dirección: \(first.address)–\(first.lastAddress)",
                        value: selectedBinding(controller, first, get: \.address, set: { $0.address = $1 }), in: 1...512)
            }
            if first.isPatched {
                Stepper("Universo: \(first.universe)", value: selectedBinding(controller, first, get: \.universe, set: { $0.universe = $1 }), in: 1...32768)
            } else {
                HStack {
                    Label("Sin patch (virtual)", systemImage: "circle.dashed").foregroundStyle(.orange)
                    Spacer()
                    Button("Patchear") { _ = controller.autoPatchSelection(universe: 1) }
                }
            }
            if single {
                ForEach(Array(first.extraPatches.enumerated()), id: \.offset) { i, extra in
                    HStack {
                        Text("Multipatch: \(extra.universe).\(extra.address)").monospacedDigit()
                        Spacer()
                        Button { controller.removeExtraPatch(first.id, at: i) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                MultipatchAdder(fixture: first)
            }
            vector("Posición (m)", get: \.position, set: { $0.position = $1 })
            vector("Rotación (°)", get: \.rotation, set: { $0.rotation = $1 })
            HStack {
                Button("Colgada") { controller.updateSelected { $0.rotation = .zero } }
                Button("En piso") { controller.updateSelected { $0.rotation = Vec3(0, 0, 180) } }
            }
            if first.profile.isMovingHead {
                HStack {
                    Toggle("Invertir pan", isOn: selectedBinding(controller, first, get: \.invertPan, set: { $0.invertPan = $1 }))
                    Toggle("Invertir tilt", isOn: selectedBinding(controller, first, get: \.invertTilt, set: { $0.invertTilt = $1 }))
                }
                .help("Invierte solo la salida DMX, para equipos montados o direccionados al revés")
            }
        }
    }

    /// Per-component bindings so editing X on a multi-selection doesn't overwrite everyone's Y/Z.
    private func vector(_ label: String, get: @escaping (Fixture) -> Vec3, set: @escaping (inout Fixture, Vec3) -> Void) -> some View {
        func component(_ axis: WritableKeyPath<Vec3, Double>) -> Binding<Double> {
            selectedBinding(controller, first, get: { get($0)[keyPath: axis] }, set: { f, v in
                var vec = get(f)
                vec[keyPath: axis] = v
                set(&f, vec)
            })
        }
        return LabeledContent(label) {
            HStack(spacing: 4) {
                TextField("X", value: component(\.x), format: .number.precision(.fractionLength(0...2)))
                TextField("Y", value: component(\.y), format: .number.precision(.fractionLength(0...2)))
                TextField("Z", value: component(\.z), format: .number.precision(.fractionLength(0...2)))
            }
            .textFieldStyle(.roundedBorder)
            .frame(width: 160)
        }
    }
}

/// Subfixture selector: which cells of the selected fixtures the faders, color and presets act on.
struct CellSelector: View {
    @Environment(ShowController.self) private var controller
    let count: Int

    var body: some View {
        let selected = controller.cellSelection
        HStack(spacing: 4) {
            Text("Celdas").font(.caption.bold()).foregroundStyle(.secondary)
            Button("Todas") { controller.selectCells([]) }
                .tint(selected.isEmpty ? .accentColor : nil)
                .help("La luminaria completa: lo que ajustes vale para todas sus celdas")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(1...count, id: \.self) { n in
                        Button("\(n)") {
                            var cells = selected
                            if NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.shift) {
                                if cells.contains(n) { cells.remove(n) } else { cells.insert(n) }
                            } else {
                                cells = [n]
                            }
                            controller.selectCells(Array(cells))
                        }
                        .tint(selected.contains(n) ? .orange : nil)
                        .frame(minWidth: 26)
                    }
                }
            }
            Divider().frame(height: 16)
            Button("Impares") { controller.selectCells([], odd: true) }
            Button("Pares") { controller.selectCells([], odd: false) }
            Button("1ª mitad") { controller.selectCells(Array(1...max(count / 2, 1))) }
            Button("2ª mitad") { controller.selectCells(Array((count / 2 + 1)...count)) }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Clic: una celda. ⇧ o ⌘ clic: suma o quita celdas. También en la línea de comandos: celda 1 thru 6, celda impares, celda todas")
    }
}
