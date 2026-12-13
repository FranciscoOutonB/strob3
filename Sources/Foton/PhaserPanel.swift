import FotonCore
import SwiftUI

/// Phaser pool: effects on any attribute with phase spread across an ordered selection.
struct PhaserPanel: View {
    @Environment(ShowController.self) private var controller
    /// The one phaser whose preview animates. Animating every card at once kept the whole window redrawing.
    @State private var live: UUID?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Phasers").font(.headline)
                Text("Efectos con desfase repartido según el orden de selección.")
                    .font(.caption).foregroundStyle(.secondary)
                Menu {
                    ForEach(PhaserAttribute.allCases, id: \.self) { attribute in
                        Button(attribute.rawValue) { controller.addPhaser(attribute) }
                    }
                } label: {
                    Label("Nuevo", systemImage: "plus")
                }
                .fixedSize()
                .disabled(controller.selection.isEmpty)
                .help("Crea un phaser con la selección, en el orden en que la elegiste")
                OrderMenu(action: controller.orderSelection) {
                    Label("Ordenar selección", systemImage: "arrow.up.arrow.down")
                }
                .fixedSize()
                .disabled(controller.selection.count < 2)
                .help("Cambia el orden de la selección según la posición; el orden define el desfase")
                Button("Parar todo") { controller.stopAllPhasers() }
                    .disabled(!controller.show.phasers.contains(where: \.running))
                Spacer(minLength: 0)
            }
            .frame(width: 190, alignment: .leading)
            .padding(12)
            Divider()
            if controller.show.phasers.isEmpty {
                ContentUnavailableView("Sin phasers", systemImage: "waveform.path",
                                       description: Text("Selecciona luminarias (o un grupo) y crea uno con Nuevo."))
                    .frame(maxWidth: .infinity)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(controller.show.phasers) { phaser in
                            PhaserCard(phaser: phaser, live: live == phaser.id) {
                                live = live == phaser.id ? nil : phaser.id
                            }
                            .frame(width: 270)
                        }
                    }
                    .padding(10)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(minHeight: 150, idealHeight: InspectorView.height, maxHeight: .infinity)
        .background(.background)
    }
}

private struct PhaserCard: View {
    @Environment(ShowController.self) private var controller
    let phaser: Phaser
    let live: Bool
    let toggleLive: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                TextField("Nombre", text: bind(\.name)).textFieldStyle(.plain).font(.headline)
                Toggle("", isOn: bind(\.running)).toggleStyle(.switch).labelsHidden()
                    .help(phaser.running ? "Detener" : "Arrancar")
            }
            HStack {
                Picker("", selection: Binding(get: { phaser.attribute },
                                              set: { v in controller.updatePhaser(phaser.id) { $0.change(attribute: v) } })) {
                    ForEach(PhaserAttribute.allCases, id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden()
                if phaser.attribute == .movement {
                    Picker("", selection: bind(\.pattern)) {
                        ForEach(MovementPattern.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .labelsHidden()
                    .help("Figura que dibujan pan y tilt")
                } else {
                    Picker("", selection: bind(\.form)) {
                        ForEach(PhaserForm.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .labelsHidden()
                    .help(phaser.attribute == .gradient ? "Rampa: el degradado avanza · Triángulo/Seno: va y vuelve" : "Forma de la onda")
                }

            }
            HStack {
                Toggle("BPM", isOn: bind(\.bpmSync))
                    .help("Sincroniza con el tempo del show (tap)")
                if phaser.bpmSync {
                    Picker("", selection: bind(\.beatsPerCycle)) {
                        ForEach([0.5, 1, 2, 4, 8, 16, 32], id: \.self) { beats in
                            Text(beats < 1 ? "½ tiempo" : "\(Int(beats)) \(beats == 1 ? "tiempo" : "tiempos")").tag(beats)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Text("por ciclo").foregroundStyle(.secondary)
                }
            }
            if !phaser.bpmSync {
                row("Velocidad", value: bind(\.speed), in: 0...2, text: "\(phaser.speed.formatted(.number.precision(.fractionLength(2)))) Hz")
            }
            let range = phaser.attribute.valueRange
            switch phaser.attribute {
            case .gradient:
                GradientEditor(stops: bind(\.gradient))
            case .movement:
                row("Pan", value: bind(\.low), in: range, text: phaser.attribute.format(phaser.low))
                row("Tilt", value: bind(\.high), in: range, text: phaser.attribute.format(phaser.high))
            default:
                row(phaser.attribute == .targetCircle ? "Radio mín" : "Desde", value: bind(\.low), in: range,
                    text: phaser.attribute.format(phaser.low))
                row(phaser.attribute == .targetCircle ? "Radio máx" : "Hasta", value: bind(\.high), in: range,
                    text: phaser.attribute.format(phaser.high))
            }
            if phaser.attribute == .targetCircle {
                Picker("Marcador", selection: Binding(get: { phaser.marker ?? Marker.mainID },
                                                      set: { v in controller.updatePhaser(phaser.id) { $0.marker = v } })) {
                    ForEach(controller.show.markers) { Text($0.name).tag($0.id) }
                }
            }
            row("Spread", value: bind(\.spread), in: 0...720, text: "\(Int(phaser.spread))°")
            HStack {
                Stepper("Alas: \(phaser.wings)", value: bind(\.wings), in: 1...8)
                Toggle("Invertir", isOn: bind(\.invert))
                    .help(phaser.attribute == .targetCircle || phaser.attribute == .movement ? "Recorre la figura al revés" : "Da vuelta la onda (1 − valor)")
                if phaser.attribute.worksPerCell {
                    Toggle("Por celda", isOn: bind(\.perCell))
                        .help("Recorre cada subfixture (píxel, cabeza) de cada luminaria en orden, en vez de la luminaria completa")
                }
                Spacer()
                Text("\(phaser.fixtureIDs.count) luminarias").font(.caption).foregroundStyle(.secondary)
            }
            PhasePreview(phaser: phaser, live: live)
                .contentShape(Rectangle())
                .onTapGesture(perform: toggleLive)
                .overlay(alignment: .topTrailing) {
                    if phaser.running {
                        Image(systemName: live ? "eye.fill" : "eye")
                            .font(.caption2)
                            .foregroundStyle(live ? Color.accentColor : .secondary)
                    }
                }
                .help(live ? "Clic para detener la vista previa" : "Clic para ver el movimiento en vivo")
            HStack {
                Button("Usar selección") { controller.phaserUseSelection(phaser.id) }
                    .disabled(controller.selection.isEmpty)
                Button("Seleccionar") {
                    controller.selection = Set(phaser.fixtureIDs)
                }
                OrderMenu(action: { controller.orderPhaser(phaser.id, $0) }) { Text("Orden") }
                    .fixedSize()
                    .help("Reordena las luminarias de este phaser según su posición")
                Spacer()
                Button(role: .destructive) { controller.deletePhaser(phaser.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
            }
            .controlSize(.small)
        }
        .controlSize(.small)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(phaser.running ? 0.9 : 0.4)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(phaser.running ? Color.green.opacity(0.7) : .clear, lineWidth: 1.5))
    }

    private func bind<T>(_ key: WritableKeyPath<Phaser, T>) -> Binding<T> {
        // Reads the show as it is now, not the copy this card was drawn with (edits refresh views a moment later).
        Binding(get: { (controller.show.phasers.first { $0.id == phaser.id } ?? phaser)[keyPath: key] },
                set: { v in controller.updatePhaser(phaser.id) { $0[keyPath: key] = v } })
    }

    private func row(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>, text: String) -> some View {
        HStack {
            Text(label).frame(width: 64, alignment: .leading)
            Slider(value: value, in: range)
            Text(text).font(.caption.monospacedDigit()).frame(width: 58, alignment: .trailing)
        }
    }
}

/// One bar per fixture showing where in the wave each one sits right now.
private struct PhasePreview: View {
    let phaser: Phaser
    /// Off: the shape at time 0, drawn once.
    let live: Bool

    var body: some View {
        if phaser.attribute == .movement {
            MovementPreview(phaser: phaser, live: live)
        } else {
            bars
        }
    }

    private var bars: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !animating)) { context in
            let t = animating ? context.date.timeIntervalSinceReferenceDate : 0
            let count = max(phaser.fixtureIDs.count, 1)
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<count, id: \.self) { i in
                    let phase = phaser.phase(time: t, index: i, count: count)
                    let wave = phaser.attribute == .targetCircle
                        ? 0.5 + 0.5 * sin((phaser.invert ? -phase : phase) * 2 * .pi)
                        : phaser.wave(phase)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(fill(phase: phase, wave: wave))
                        .frame(height: phaser.attribute == .gradient ? 20 : 3 + 17 * wave)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 20, alignment: .bottom)
        }
    }

    private var animating: Bool { live && phaser.running }

    private func hue(_ h: Double) -> Color { Color(hue: h - h.rounded(.down), saturation: 1, brightness: 1) }

    private func fill(phase: Double, wave: Double) -> Color {
        switch phaser.attribute {
        case .hue: return hue(wave)
        case .gradient:
            let c = phaser.color(phase)
            return Color(red: c.0, green: c.1, blue: c.2)
        default: return .accentColor
        }
    }
}

/// The movement's shape with a dot per fixture where it is right now.
private struct MovementPreview: View {
    let phaser: Phaser
    let live: Bool

    var body: some View {
        let animating = live && phaser.running
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !animating)) { context in
            let t = animating ? context.date.timeIntervalSinceReferenceDate : 0
            Canvas { ctx, size in
                let maxSize = max(phaser.low, phaser.high, 1)
                let sx = (size.width / 2 - 4) * phaser.low / maxSize, sy = (size.height / 2 - 4) * phaser.high / maxSize
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                func point(_ phase: Double) -> CGPoint {
                    let p = phaser.pattern.point(phaser.invert ? -phase : phase)
                    return CGPoint(x: c.x + p.x * sx, y: c.y - p.y * sy)
                }
                var path = Path()
                for i in 0...120 {
                    let q = point(Double(i) / 120)
                    i == 0 ? path.move(to: q) : path.addLine(to: q)
                }
                ctx.stroke(path, with: .color(.secondary.opacity(0.5)), lineWidth: 1)
                let count = max(phaser.fixtureIDs.count, 1)
                for i in 0..<count {
                    let q = point(phaser.phase(time: t, index: i, count: count))
                    ctx.fill(Path(ellipseIn: CGRect(x: q.x - 3, y: q.y - 3, width: 6, height: 6)), with: .color(.orange))
                }
            }
        }
        .frame(height: 56)
    }
}

/// Edits a gradient: presets, and each color with its position.
struct GradientEditor: View {
    @Binding var stops: [GradientStop]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                LinearGradient(stops: stops.sorted { $0.position < $1.position }.map {
                    .init(color: Color(red: $0.red, green: $0.green, blue: $0.blue), location: $0.position)
                }, startPoint: .leading, endPoint: .trailing)
                .frame(height: 14)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                Menu("Preset") {
                    ForEach(GradientStop.presets, id: \.name) { preset in
                        Button(preset.name) { stops = preset.stops }
                    }
                }
                .fixedSize()
            }
            ForEach(stops.indices, id: \.self) { i in
                HStack(spacing: 6) {
                    ColorPicker("", selection: Binding(
                        get: { Color(red: stops[i].red, green: stops[i].green, blue: stops[i].blue) },
                        set: { color in
                            // One write: three separate ones would each start from the old color.
                            guard let c = NSColor(color).usingColorSpace(.sRGB), stops.indices.contains(i) else { return }
                            var edited = stops
                            edited[i].red = Double(c.redComponent)
                            edited[i].green = Double(c.greenComponent)
                            edited[i].blue = Double(c.blueComponent)
                            stops = edited
                        }), supportsOpacity: false)
                        .labelsHidden()
                    Slider(value: Binding(get: { stops[i].position }, set: { if stops.indices.contains(i) { stops[i].position = $0 } }),
                           in: 0...1)
                    Button { stops.remove(at: i) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .disabled(stops.count <= 2)
                }
            }
            Button {
                // New color halfway along the widest gap, with the color already there.
                let sorted = stops.sorted { $0.position < $1.position }
                let widest = zip(sorted, sorted.dropFirst()).max { $0.1.position - $0.0.position < $1.1.position - $1.0.position }
                let at = widest.map { ($0.position + $1.position) / 2 } ?? 0.5
                let c = GradientStop.sample(stops, at: at)
                stops.append(GradientStop(at, c.0, c.1, c.2))
            } label: {
                Label("Color", systemImage: "plus")
            }
            .buttonStyle(.borderless)
        }
    }
}
