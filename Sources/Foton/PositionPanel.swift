import AppKit
import FotonCore
import SwiftUI

/// Square pad for two angles. Dragging is relative (the heads move by the drag, so clicking never makes them
/// jump and a group keeps its spread); ⇧ (or ⌥) while dragging is fine. Double click sends everything to that point.
struct XYPad: View {
    /// Dots to draw, -1…1 on each axis (x right, y up).
    var points: [CGPoint]
    /// Dot drawn bigger and in the accent color (the one being edited).
    var highlighted: Int? = nil
    var tint: Color = .orange
    /// Drag delta in pad units: crossing the whole pad = 2 (from -1 to 1). Already scaled down in fine mode (⇧ / ⌥).
    var onDrag: (CGVector) -> Void
    /// Double click, in -1…1. Nil = no absolute moves.
    var onSet: ((CGPoint) -> Void)? = nil

    @State private var last: CGSize?
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.35))
                Canvas { ctx, size in
                    var grid = Path()
                    for i in 1..<4 {
                        let x = size.width * Double(i) / 4, y = size.height * Double(i) / 4
                        grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height))
                        grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    ctx.stroke(grid, with: .color(.secondary.opacity(0.25)), lineWidth: 0.5)
                    var cross = Path()
                    cross.move(to: CGPoint(x: size.width / 2, y: 0)); cross.addLine(to: CGPoint(x: size.width / 2, y: size.height))
                    cross.move(to: CGPoint(x: 0, y: size.height / 2)); cross.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                    ctx.stroke(cross, with: .color(.secondary.opacity(0.6)), lineWidth: 1)
                    for (i, p) in points.enumerated() {
                        let c = CGPoint(x: (min(max(p.x, -1), 1) + 1) / 2 * size.width,
                                        y: (1 - (min(max(p.y, -1), 1) + 1) / 2) * size.height)
                        let r = i == highlighted ? 6.0 : 4.0
                        let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                        ctx.fill(dot, with: .color(i == highlighted || highlighted == nil ? tint : tint.opacity(0.35)))
                        ctx.stroke(dot, with: .color(.black.opacity(0.6)), lineWidth: 0.5)
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(focused ? tint : .secondary.opacity(0.4), lineWidth: focused ? 1.5 : 0.5))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { g in
                        let previous = last ?? .zero
                        last = g.translation
                        let fine = FineMode.scale // ⇧ or ⌥: 10× finer
                        let dx = (g.translation.width - previous.width) / max(size.width, 1) * 2 * fine
                        let dy = -(g.translation.height - previous.height) / max(size.height, 1) * 2 * fine
                        if dx != 0 || dy != 0 { onDrag(CGVector(dx: dx, dy: dy)) }
                    }
                    .onEnded { _ in last = nil }
            )
            .simultaneousGesture(
                SpatialTapGesture(count: 2).onEnded { tap in
                    onSet?(CGPoint(x: tap.location.x / max(size.width, 1) * 2 - 1,
                                   y: 1 - tap.location.y / max(size.height, 1) * 2))
                }
            )
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onTapGesture { focused = true }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                // Arrows: 1 % of the pad; ⇧ 0.1 % (fine, like dragging), ⌥ 5 %.
                let step = press.modifiers.contains(.shift) ? 0.002 : press.modifiers.contains(.option) ? 0.1 : 0.02
                switch press.key {
                case .leftArrow: onDrag(CGVector(dx: -step, dy: 0))
                case .rightArrow: onDrag(CGVector(dx: step, dy: 0))
                case .upArrow: onDrag(CGVector(dx: 0, dy: step))
                default: onDrag(CGVector(dx: 0, dy: -step))
                }
                return .handled
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// XY pad driving pan/tilt of the selected moving heads (in the programmer).
struct SelectionXYPad: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        let heads = controller.selectedFixtures.filter(\.profile.isMovingHead)
        let shown = heads.compactMap { controller.programmedFixture($0.id) }
        // The pad spans the widest head of the selection; each dot is placed on its own range.
        let panSpan = max(heads.map(\.profile.panRange).max() ?? 540, 1)
        let tiltSpan = max(heads.map(\.profile.tiltRange).max() ?? 270, 1)
        XYPad(points: shown.map { CGPoint(x: $0.state.pan / max($0.profile.panRange / 2, 0.001),
                                          y: $0.state.tilt / max($0.profile.tiltRange / 2, 0.001)) },
              onDrag: { d in controller.nudgeSelected(pan: d.dx * panSpan / 2, tilt: d.dy * tiltSpan / 2) },
              onSet: { p in controller.positionSelected(pan: p.x * panSpan / 2, tilt: p.y * tiltSpan / 2) })
            .help("Arrastra: mueve las cabezas seleccionadas (conservan su abanico). ⇧ arrastrando: fino (10×). "
                + "Doble clic: todas a ese punto. Clic y flechas: pasos (⇧ fino, ⌥ grande). Control: gatillo = fino")
            .disabled(heads.isEmpty)
            .opacity(heads.isEmpty ? 0.4 : 1)
    }
}

/// Mirror toggles for symmetric programming with the pad and the gamepad.
struct MirrorToggles: View {
    @Environment(ShowController.self) private var controller
    /// Short labels, for the inspector.
    var compact = false

    var body: some View {
        @Bindable var controller = controller
        let heads = controller.selectedFixtures.filter(\.profile.isMovingHead)
        let mirrored = controller.mirroredSelection.count
        HStack(spacing: compact ? 4 : 8) {
            Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                .foregroundStyle(controller.mirrorPan || controller.mirrorTilt ? Color.accentColor : .secondary)
            Toggle(compact ? "Pan" : "Espejo pan", isOn: $controller.mirrorPan)
            Toggle(compact ? "Tilt" : "Espejo tilt", isOn: $controller.mirrorTilt)
            if mirrored > 0 && !compact {
                Text("\(mirrored)/\(heads.count) en espejo").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
        .help("Programación simétrica: las cabezas de la mitad izquierda de la selección (en x) se mueven en espejo "
            + "con el pad, el control, Home y el doble clic. Se graba así en el cue; no cambia las luminarias ni los cues que ya tienes.")
    }
}

/// Position panel: big XY pad for the selection and the position calibration of every head.
struct PositionPanel: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Pad XY").font(.headline)
                    Spacer()
                    if let pad = controller.gamepad.connected {
                        if controller.gamepad.fineActive {
                            Text("Fino").font(.caption2.bold()).foregroundStyle(.orange)
                                .padding(.horizontal, 4)
                                .background(Capsule().stroke(.orange))
                        }
                        Label("\(pad) · Ejec \(controller.gamepad.driver.executor)\(controller.gamepad.driver.shiftActive ? " ⧉" : "")",
                              systemImage: "gamecontroller.fill")
                            .font(.caption).foregroundStyle(.green).lineLimit(1)
                            .help(GamepadInput.help)
                    } else {
                        Image(systemName: "gamecontroller").foregroundStyle(.secondary)
                            .help("Conecta un control de Xbox (Bluetooth o USB). " + GamepadInput.help)
                    }
                }
                SelectionXYPad().frame(maxWidth: 240, maxHeight: 240)
                MirrorToggles()
                readout
                HStack(spacing: 4) {
                    Button("Home") { controller.positionSelected(pan: 0, tilt: 0) }
                    Button("Apuntar al marcador") {
                        if let m = controller.activeMarker {
                            controller.aimSelected(at: controller.markerPositions[m.id] ?? m.spatial.center)
                        }
                    }
                }
                .controlSize(.small)
                .disabled(!controller.selectedFixtures.contains(where: \.profile.isMovingHead))
            }
            .frame(width: 250, alignment: .leading)
            .padding(12)
            Divider()
            CalibrationView().padding(12).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 150, idealHeight: InspectorView.height, maxHeight: .infinity)
        .background(.background)
    }

    @ViewBuilder private var readout: some View {
        let heads = controller.selectedFixtures.filter(\.profile.isMovingHead)
        if let first = heads.first, let f = controller.programmedFixture(first.id) {
            Text(String(format: "Pan %.1f°   Tilt %.1f°", f.state.pan, f.state.tilt)
                 + (heads.count > 1 ? "   (\(heads.count) cabezas)" : ""))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        } else {
            Text("Selecciona cabezas móviles").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Calibration, two ways. Guided: each head goes to the software's 0 and two probe poses, the guide says
/// where the real beam must be, and you fix the zero (offsets) and the sense of each axis (reversed).
/// At the marker: every head aims at the same marker and you nudge each real beam onto the real mark.
/// The correction lives in the fixture (DMX output only) and is saved with the show.
private struct CalibrationView: View {
    enum Mode: String, CaseIterable {
        case guided = "Punto 0 y ejes"
        case marker = "Al marcador"
    }

    @Environment(ShowController.self) private var controller
    @State private var heads: [UUID] = []
    @State private var current = 0
    @State private var marker: UUID?
    @State private var solo = true
    @State private var mode: Mode = .guided
    @State private var step: CalibrationGuide.Step = .zero

    private var running: Bool { !heads.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Calibrar posición").font(.headline)
                Picker("", selection: Binding(get: { mode }, set: { mode = $0; step = .zero; applyLook() })) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if running {
                    Button("Terminar") { stop() }.keyboardShortcut(.cancelAction)
                }
            }
            if running { session } else { intro }
        }
        .controlSize(.small)
        .onDisappear { if running { stop() } }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(mode == .guided
                 ? "Cada cabeza va al punto 0 del software y a dos posiciones de prueba; te digo hacia dónde debe ir el haz real. "
                    + "Ajustas el cero y, si un eje gira al revés, lo inviertes en el equipo. El software no cambia: la cabeza real pasa a seguir sus ejes."
                 : "Pon un marcador en un punto que puedas ver en el escenario real (una cruz de cinta en el piso). "
                    + "Todas las cabezas le apuntan en blanco; las vas recorriendo y mueves cada haz real hasta la cruz.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if mode == .marker {
                    Picker("Marcador", selection: Binding(get: { marker ?? controller.activeMarkerID }, set: { marker = $0 })) {
                        ForEach(controller.show.markers) { Text($0.name).tag($0.id) }
                    }
                    .frame(maxWidth: 220)
                }
                Toggle("Una a la vez", isOn: $solo).help("Solo enciende la cabeza que estás calibrando")
            }
            HStack {
                Button(startTitle) { start() }
                    .buttonStyle(.borderedProminent)
                    .disabled(candidates.isEmpty || (mode == .marker && controller.show.markers.isEmpty))
                let calibrated = controller.movingHeads.filter(\.isCalibrated)
                if !calibrated.isEmpty {
                    Text("\(calibrated.count) calibradas").font(.caption).foregroundStyle(.secondary)
                    Button("Borrar todas") { controller.resetCalibration(calibrated.map(\.id)) }
                }
            }
        }
    }

    private var candidates: [Fixture] {
        let selected = controller.selectedFixtures.filter(\.profile.isMovingHead)
        return selected.isEmpty ? controller.movingHeads : selected
    }

    private var startTitle: String {
        let selected = controller.selectedFixtures.filter(\.profile.isMovingHead).count
        return selected > 0 ? "Empezar con la selección (\(selected))" : "Empezar con todas (\(controller.movingHeads.count))"
    }

    /// Which correction axes the current step lets you touch (the guided steps isolate one at a time).
    private var axes: (pan: Bool, tilt: Bool) {
        guard mode == .guided else { return (true, true) }
        switch step {
        case .zero: return (false, true)
        case .tilt: return (true, false)
        case .pan, .done: return (false, false)
        }
    }

    private func nudge(_ id: UUID, pan: Double, tilt: Double) {
        let a = axes
        let p = a.pan ? pan : 0, t = a.tilt ? tilt : 0
        if p != 0 || t != 0 { controller.nudgeCalibration(id, pan: p, tilt: t) }
    }

    @ViewBuilder private var session: some View {
        let fixtures = heads.compactMap { id in controller.show.fixtures.first { $0.id == id } }
        if let head = fixtures.indices.contains(current) ? fixtures[current] : nil {
            let drag = ShowController.calibrationDragRange
            // The pad shows ±45° and widens in 45° steps so a big correction stays on it.
            let biggest = fixtures.map { max(abs($0.panOffset), abs($0.tiltOffset)) }.max() ?? 0
            let scale = max(drag, (biggest / drag).rounded(.up) * drag)
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 6) {
                    XYPad(points: fixtures.map { CGPoint(x: $0.panOffset / scale, y: $0.tiltOffset / scale) },
                          highlighted: current, tint: .cyan,
                          onDrag: { d in
                              // Same feel at any scale: a slow drag gives tenths of a degree.
                              nudge(head.id, pan: d.dx * drag / 4, tilt: d.dy * drag / 4)
                          })
                        .frame(width: 170, height: 170)
                        .opacity(axes.pan || axes.tilt ? 1 : 0.4)
                        .help("Mueve el haz real de esta cabeza. ⇧ arrastrando: fino (10×). Clic y flechas: pasos (⇧ fino)")
                    Text(String(format: "Pan %+.2f°   Tilt %+.2f°", head.panOffset, head.tiltOffset))
                        .font(.caption.monospacedDigit())
                    Text("Pad ±\(Int(scale))°").font(.caption2).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Button { go(-1) } label: { Image(systemName: "chevron.left") }
                            .keyboardShortcut("[", modifiers: [])
                        Text("\(current + 1) / \(fixtures.count)").monospacedDigit()
                        Button { go(1) } label: { Image(systemName: "chevron.right") }
                            .keyboardShortcut("]", modifiers: [])
                        Text(head.name).font(.headline).lineLimit(1)
                    }
                    .help("[ y ]: anterior / siguiente")
                    if mode == .guided { guide(head) }
                    HStack(spacing: 8) {
                        Toggle("Pan al revés", isOn: Binding(get: { head.panReversed },
                                                             set: { controller.setReversed(head.id, pan: $0) }))
                            .help("La cabeza real gira el pan al revés que el software. Solo cambia la salida DMX")
                        Toggle("Tilt al revés", isOn: Binding(get: { head.tiltReversed },
                                                              set: { controller.setReversed(head.id, tilt: $0) }))
                            .help("La cabeza real inclina al lado contrario que el software. Solo cambia la salida DMX")
                        Button("Girar 180°") { controller.turnAround(head.id) }
                            .help("Gira la cabeza 180° en el software (yaw), para que coincida con el visualizador. "
                                + "Rotación actual \(Int(head.rotation.y.rounded()))°")
                    }
                    HStack(spacing: 4) {
                        Button("Sin corrección") { controller.resetCalibration([head.id]) }
                        Toggle("Una a la vez", isOn: Binding(get: { solo }, set: { solo = $0; applyLook() }))
                    }
                    let steps: [(Double, String)] = [(-10, "−10"), (-1, "−1"), (-0.1, "−.1"), (0.1, "+.1"), (1, "+1"), (10, "+10")]
                    HStack(spacing: 4) {
                        Text("Pan").frame(width: 28, alignment: .leading)
                        ForEach(steps, id: \.1) { step, label in
                            Button(label) { nudge(head.id, pan: step, tilt: 0) }
                        }
                    }
                    .disabled(!axes.pan)
                    .help("Pasos de corrección de pan, en grados (hasta ±\(Int(ShowController.calibrationLimit))°)")
                    HStack(spacing: 4) {
                        Text("Tilt").frame(width: 28, alignment: .leading)
                        ForEach(steps, id: \.1) { step, label in
                            Button(label) { nudge(head.id, pan: 0, tilt: step) }
                        }
                    }
                    .disabled(!axes.tilt)
                    .help("Pasos de corrección de tilt, en grados (hasta ±\(Int(ShowController.calibrationLimit))°)")
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(fixtures.enumerated()), id: \.element.id) { i, f in
                                Button { current = i; step = .zero; focusCurrent() } label: {
                                    HStack {
                                        Image(systemName: f.isCalibrated ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(f.isCalibrated ? .green : .secondary)
                                        Text(f.name).lineLimit(1)
                                        Spacer()
                                        Text(String(format: "%+.1f° %+.1f°", f.panOffset, f.tiltOffset)
                                             + (f.panReversed ? " ⇆P" : "") + (f.tiltReversed ? " ⇅T" : ""))
                                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 4)
                                    .background(i == current ? Color.cyan.opacity(0.25) : .clear)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 90)
                }
            }
        } else {
            Text("Las cabezas de la calibración ya no están en el show.").foregroundStyle(.secondary)
        }
    }

    /// The current guided step: what the real beam must do and the answers.
    @ViewBuilder private func guide(_ head: Fixture) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(step.title).font(.subheadline.bold())
            Text(CalibrationGuide.expectation(head, step))
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 4) {
                switch step {
                case .zero:
                    Button("Ya apunta así") { setStep(.tilt) }.buttonStyle(.borderedProminent)
                case .tilt:
                    Button("Coincide") { setStep(.pan) }.buttonStyle(.borderedProminent)
                    Button("Va al lado contrario") { controller.setReversed(head.id, tilt: !head.tiltReversed) }
                        .help("Invierte el tilt del equipo y vuelve a mirar. Si cae girado de lado, ajusta el pan con el pad")
                case .pan:
                    Button("Coincide") { setStep(.done) }.buttonStyle(.borderedProminent)
                    Button("Gira al revés") { controller.setReversed(head.id, pan: !head.panReversed) }
                        .help("Invierte el pan del equipo y vuelve a mirar")
                case .done:
                    Button("Siguiente cabeza") { go(1) }.buttonStyle(.borderedProminent)
                        .disabled(heads.count < 2)
                }
                if step != .zero {
                    Button("Atrás") { setStep(CalibrationGuide.Step(rawValue: step.rawValue - 1) ?? .zero) }
                }
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.cyan.opacity(0.08)))
    }

    private func setStep(_ s: CalibrationGuide.Step) {
        step = s
        applyLook()
    }

    private func start() {
        heads = candidates.map(\.id)
        current = 0
        step = .zero
        if marker == nil { marker = controller.activeMarkerID }
        focusCurrent()
        // The gamepad corrects the head being calibrated (the one focusCurrent selects) and walks the list.
        let controller = controller
        controller.gamepad.calibration = .init(
            nudge: { pan, tilt in
                guard let id = controller.selectedFixtures.first?.id else { return }
                nudge(id, pan: pan, tilt: tilt)
            },
            step: { go($0) })
    }

    private func go(_ by: Int) {
        guard !heads.isEmpty else { return }
        current = (current + by + heads.count) % heads.count
        step = .zero
        focusCurrent()
    }

    /// Selects the head being calibrated (so it shows in the plan and 3D) and lights it.
    private func focusCurrent() {
        guard heads.indices.contains(current) else { return }
        controller.selectFixtures([heads[current]])
        applyLook()
    }

    private func applyLook() {
        guard heads.indices.contains(current) else { return }
        let lit = solo ? heads[current] : nil
        switch mode {
        case .guided:
            let pose = CalibrationGuide.pose(step)
            controller.calibrationPose(heads, pan: pose.pan, tilt: pose.tilt, solo: lit)
        case .marker:
            controller.calibrationLook(heads, marker: marker ?? controller.activeMarkerID, solo: lit)
        }
    }

    private func stop() {
        controller.gamepad.calibration = nil
        controller.releaseProgrammer(heads)
        heads = []
    }
}
