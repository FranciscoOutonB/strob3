import FotonCore
import SwiftUI

/// Pixel patterns: parametric animations over the cells of panels, bars and strobes.
struct PatternPanel: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Patrones").font(.headline)
                Text("Animaciones sobre las celdas (píxeles, zonas) de varias luminarias según dónde están.")
                    .font(.caption).foregroundStyle(.secondary)
                Menu {
                    ForEach(PixelPatternKind.allCases, id: \.self) { kind in
                        Button(kind.rawValue) { controller.addPattern(kind) }
                    }
                } label: {
                    Label("Nuevo", systemImage: "plus")
                }
                .fixedSize()
                .disabled(controller.selection.isEmpty)
                .help("Con la selección; el orden cuenta para el chase")
                Button("Parar todo") {
                    for p in controller.show.patterns { controller.updatePattern(p.id) { $0.running = false } }
                }
                .disabled(!controller.show.patterns.contains(where: \.running))
                Spacer(minLength: 0)
            }
            .frame(width: 190, alignment: .leading)
            .padding(12)
            Divider()
            if controller.show.patterns.isEmpty {
                ContentUnavailableView("Sin patrones", systemImage: "square.grid.3x3.fill",
                                       description: Text("Selecciona barras, strobes o paneles y crea uno con Nuevo."))
                    .frame(maxWidth: .infinity)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(controller.show.patterns) { PatternCard(effect: $0).frame(width: 300) }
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

private struct PatternCard: View {
    @Environment(ShowController.self) private var controller
    let effect: PixelEffect

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                TextField("Nombre", text: bind(\.name)).textFieldStyle(.plain).font(.headline)
                Toggle("", isOn: bind(\.running)).toggleStyle(.switch).labelsHidden()
                    .help(effect.running ? "Detener" : "Arrancar")
            }
            PixelPreview(effect: effect, fixtures: controller.show.fixtures)
            HStack {
                Picker("", selection: bind(\.pattern)) {
                    ForEach(PixelPatternKind.allCases, id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden()
                Picker("", selection: bind(\.output)) {
                    ForEach(PixelOutput.allCases, id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden()
                .help("Qué mueve el patrón: el color (del degradado), el dimmer de cada píxel, o ambos")
            }
            Picker("", selection: bind(\.view)) {
                ForEach(PixelView.allCases, id: \.self) { Text($0.rawValue) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .help("Auto: el plano donde están los píxeles (la cara de un panel aunque esté rotado) · Frente · Planta · Matriz: en orden, sin importar el rig")
            Stepper(columnsLabel, value: bind(\.columns), in: 0...64)
                .help(effect.view == .matrix
                      ? "Columnas de la matriz (0 = una fila por luminaria)"
                      : "Paneles multizona: reparte las celdas de cada luminaria en una rejilla con estas columnas (0 = en línea)")
            HStack {
                Toggle("BPM", isOn: bind(\.bpmSync))
                if effect.bpmSync {
                    Picker("", selection: bind(\.beatsPerCycle)) {
                        ForEach([0.5, 1, 2, 4, 8, 16], id: \.self) { b in
                            Text(b < 1 ? "½ tiempo" : "\(Int(b)) \(b == 1 ? "tiempo" : "tiempos")").tag(b)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Toggle("Invertir", isOn: bind(\.invert))
            }
            if !effect.bpmSync {
                row("Velocidad", bind(\.speed), -2...2, String(format: "%.2f c/s", effect.speed))
            }
            row("Escala", bind(\.scale), 0.25...8, String(format: "%.2f×", effect.scale))
            if [.bars, .wipe, .wave, .fire, .colorScroll].contains(effect.pattern) {
                row("Ángulo", bind(\.angle), 0...360, "\(Int(effect.angle))°")
            }
            if [.bars, .rings, .spiral, .chase].contains(effect.pattern) {
                row("Ancho", bind(\.width), 0.02...1, "\(Int(effect.width * 100)) %")
            }
            if [.bars, .rings, .spiral, .chase, .wipe, .sparkle].contains(effect.pattern) {
                row("Suave", bind(\.softness), 0...1, "\(Int(effect.softness * 100)) %")
            }
            if effect.pattern == .sparkle {
                row("Densidad", bind(\.density), 0...1, "\(Int(effect.density * 100)) %")
            }
            if [.rings, .spiral].contains(effect.pattern) {
                row("Centro X", bind(\.centerU), 0...1, String(format: "%.2f", effect.centerU))
                row("Centro Y", bind(\.centerV), 0...1, String(format: "%.2f", effect.centerV))
            }
            row("Nivel", bind(\.level), 0...1, "\(Int(effect.level * 100)) %")
            if effect.output != .dimmer {
                GradientEditor(stops: bind(\.gradient))
            }
            HStack {
                Button("Usar selección") {
                    let ids = controller.selectedFixtures.map(\.id)
                    controller.updatePattern(effect.id) { $0.fixtureIDs = ids }
                }
                .disabled(controller.selection.isEmpty)
                Button("Seleccionar") { controller.selection = Set(effect.fixtureIDs) }
                OrderMenu(action: { controller.orderPattern(effect.id, $0) }) { Text("Orden") }
                    .fixedSize()
                Spacer()
                Button(role: .destructive) { controller.deletePattern(effect.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
            }
        }
        .controlSize(.small)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(effect.running ? 0.9 : 0.4)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(effect.running ? Color.green.opacity(0.7) : .clear, lineWidth: 1.5))
    }

    private var columnsLabel: String {
        if effect.view == .matrix {
            return effect.columns == 0 ? "Matriz: una fila por luminaria" : "Matriz de \(effect.columns) columnas"
        }
        return effect.columns == 0 ? "Celdas en línea" : "Celdas en \(effect.columns) columnas"
    }

    private func bind<T>(_ key: WritableKeyPath<PixelEffect, T>) -> Binding<T> {
        Binding(get: { (controller.show.patterns.first { $0.id == effect.id } ?? effect)[keyPath: key] },
                set: { v in controller.updatePattern(effect.id) { $0[keyPath: key] = v } })
    }

    private func row(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ text: String) -> some View {
        HStack {
            Text(label).frame(width: 64, alignment: .leading)
            Slider(value: value, in: range)
            Text(text).font(.caption.monospacedDigit()).frame(width: 64, alignment: .trailing)
        }
    }
}

/// The mapped pixels as they light right now (color × level).
private struct PixelPreview: View {
    let effect: PixelEffect
    let fixtures: [Fixture]

    var body: some View {
        let pixels = effect.pixels(fixtures)
        TimelineView(.animation(minimumInterval: 1 / 25, paused: !effect.running)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
                guard !pixels.isEmpty else { return }
                // Dot size from the closest neighbours, so dense panels don't overlap.
                let dot = max(3, min(14, size.width / CGFloat(max(sqrt(Double(pixels.count)) * 2.2, 4))))
                let t = effect.cycles(time: effect.running ? time : 0, beats: time * 2)
                for px in pixels {
                    let x = effect.value(px, count: pixels.count, t: t)
                    let rgb = effect.output == .dimmer ? (1.0, 1.0, 1.0) : GradientStop.sample(effect.gradient, at: x)
                    let k = effect.output == .color ? 1 : x
                    let p = CGPoint(x: 6 + px.u * (size.width - 12), y: size.height - 6 - px.v * (size.height - 12))
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - dot / 2, y: p.y - dot / 2, width: dot, height: dot)),
                             with: .color(Color(red: rgb.0 * k, green: rgb.1 * k, blue: rgb.2 * k)))
                }
            }
        }
        .frame(height: 90)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .help("\(pixels.count) píxeles mapeados")
    }
}
