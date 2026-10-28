import FotonCore
import SwiftUI

/// Phaser pool: effects on any attribute with phase spread across an ordered selection.
struct PhaserPanel: View {
    @Environment(ShowController.self) private var controller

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
                        ForEach(controller.show.phasers) { PhaserCard(phaser: $0).frame(width: 270) }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                TextField("Nombre", text: bind(\.name)).textFieldStyle(.plain).font(.headline)
                Toggle("", isOn: bind(\.running)).toggleStyle(.switch).labelsHidden()
                    .help(phaser.running ? "Detener" : "Arrancar")
            }
            HStack {
                Picker("", selection: bind(\.attribute)) {
                    ForEach(PhaserAttribute.allCases, id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden()
                Picker("", selection: bind(\.form)) {
                    ForEach(PhaserForm.allCases, id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden()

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
            row(phaser.attribute == .targetCircle ? "Radio mín" : "Desde", value: bind(\.low), in: range,
                text: phaser.attribute.format(phaser.low))
            row(phaser.attribute == .targetCircle ? "Radio máx" : "Hasta", value: bind(\.high), in: range,
                text: phaser.attribute.format(phaser.high))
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
                    .help(phaser.attribute == .targetCircle ? "Gira en sentido contrario" : "Da vuelta la onda (1 − valor)")
                Spacer()
                Text("\(phaser.fixtureIDs.count) luminarias").font(.caption).foregroundStyle(.secondary)
            }
            PhasePreview(phaser: phaser)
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
        Binding(get: { phaser[keyPath: key] }, set: { v in controller.updatePhaser(phaser.id) { $0[keyPath: key] = v } })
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

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !phaser.running)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let count = max(phaser.fixtureIDs.count, 1)
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<count, id: \.self) { i in
                    let phase = phaser.phase(time: phaser.running ? t : 0, index: i, count: count)
                    let wave = phaser.attribute == .targetCircle
                        ? 0.5 + 0.5 * sin((phaser.invert ? -phase : phase) * 2 * .pi)
                        : phaser.wave(phase)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(phaser.attribute == .hue ? hue(wave) : Color.accentColor)
                        .frame(height: 3 + 17 * wave)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 20, alignment: .bottom)
        }
    }

    private func hue(_ h: Double) -> Color { Color(hue: h - h.rounded(.down), saturation: 1, brightness: 1) }
}
