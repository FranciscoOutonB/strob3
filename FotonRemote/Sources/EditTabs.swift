import FotonCore
import SwiftUI

// Editing the show that runs on this iPad: phasers, pixel patterns and the patch.
// Changes go live at once; «Guardar» (engrane) writes them to the show file, which opens the same on the Mac.

/// Shown in place of an edit tab while the iPad is a remote of the Mac.
struct EditOnlyInShowMode: View {
    let what: String

    var body: some View {
        ContentUnavailableView("Disponible en «Show en esta iPad»",
                               systemImage: "ipad.landscape",
                               description: Text("En modo control remoto, \(what) se editan en STROB3 en la Mac."))
            .foregroundStyle(Palette.dim)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Selection count and a hint: new effects use the selection made in Planta or Luminarias.
private struct SelectionHint: View {
    @Environment(FotonLink.self) private var link

    var body: some View {
        let n = link.status.selectionCount
        Label(n == 0 ? "Sin selección (elige luminarias en Planta)" : "Selección: \(n) luminaria\(n == 1 ? "" : "s")",
              systemImage: "cursorarrow.rays")
            .font(.callout)
            .foregroundStyle(n == 0 ? Palette.dim : Palette.text)
    }
}

/// Label, slider and value, sized for fingers.
struct SliderRow: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Text(label).frame(width: 84, alignment: .leading).foregroundStyle(Palette.dim)
            Slider(value: $value, in: range)
            Text(text).font(.callout.monospacedDigit()).frame(width: 74, alignment: .trailing)
        }
    }
}

/// Gradient presets as swatches (the Mac has the full stop editor).
private struct GradientPresets: View {
    @Binding var stops: [GradientStop]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(GradientStop.presets, id: \.name) { preset in
                    Button { stops = preset.stops } label: {
                        VStack(spacing: 2) {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(LinearGradient(stops: preset.stops.map {
                                    .init(color: Color(red: $0.red, green: $0.green, blue: $0.blue), location: $0.position)
                                }, startPoint: .leading, endPoint: .trailing))
                                .frame(width: 70, height: 26)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(stops == preset.stops ? Color.white : .clear, lineWidth: 2))
                            Text(preset.name).font(.caption2).foregroundStyle(Palette.dim)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private let beatChoices: [Double] = [0.5, 1, 2, 4, 8, 16, 32]
private func beatsLabel(_ beats: Double) -> String {
    beats < 1 ? "½ tiempo" : "\(Int(beats)) \(beats == 1 ? "tiempo" : "tiempos")"
}

/// Card frame shared by phasers and patterns.
private struct EffectCard<Content: View>: View {
    let running: Bool
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14).fill(Palette.well.opacity(running ? 1 : 0.6)))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(running ? Palette.go.opacity(0.7) : .clear, lineWidth: 2))
    }
}

// MARK: - Phasers

struct PhasersTab: View {
    @Environment(ShowHost.self) private var host
    @Environment(FotonLink.self) private var link

    var body: some View {
        if link.mode != .show {
            EditOnlyInShowMode(what: "los phasers")
        } else {
            let _ = host.revision
            let phasers = host.runner.show.phasers
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    SelectionHint()
                    Spacer()
                    Button("Parar todo") { host.edit { $0.stopAllPhasers() } }
                        .disabled(!phasers.contains(where: \.running))
                    Menu {
                        ForEach(PhaserAttribute.allCases, id: \.self) { a in
                            Button(a.rawValue) { host.edit { $0.addPhaser(a) } }
                        }
                    } label: {
                        Label("Nuevo", systemImage: "plus.circle.fill").font(.headline)
                    }
                    .disabled(link.status.selectionCount == 0)
                }
                .buttonStyle(.bordered)
                if phasers.isEmpty {
                    ContentUnavailableView("Sin phasers", systemImage: "waveform.path",
                                           description: Text("Selecciona luminarias (o un grupo) y crea uno con Nuevo: dimmer, arcoíris, pan/tilt, movimiento, degradado…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 540), spacing: 12)], spacing: 12) {
                            ForEach(phasers) { PhaserCard(phaser: $0) }
                        }
                    }
                }
            }
        }
    }
}

private struct PhaserCard: View {
    @Environment(ShowHost.self) private var host
    let phaser: Phaser

    var body: some View {
        EffectCard(running: phaser.running) {
            HStack {
                TextField("Nombre", text: bind(\.name)).font(.headline)
                Toggle("", isOn: bind(\.running)).labelsHidden().tint(Palette.go)
            }
            HStack {
                Picker("Atributo", selection: Binding(get: { phaser.attribute },
                                                      set: { v in update { $0.change(attribute: v) } })) {
                    ForEach(PhaserAttribute.allCases, id: \.self) { Text($0.rawValue) }
                }
                if phaser.attribute == .movement {
                    Picker("Figura", selection: bind(\.pattern)) {
                        ForEach(MovementPattern.allCases, id: \.self) { Text($0.rawValue) }
                    }
                } else {
                    Picker("Forma", selection: bind(\.form)) {
                        ForEach(PhaserForm.allCases, id: \.self) { Text($0.rawValue) }
                    }
                }
                Spacer()
            }
            .pickerStyle(.menu)
            HStack {
                Toggle("BPM", isOn: bind(\.bpmSync)).fixedSize()
                if phaser.bpmSync {
                    Picker("", selection: bind(\.beatsPerCycle)) {
                        ForEach(beatChoices, id: \.self) { Text(beatsLabel($0)).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Text("por ciclo").foregroundStyle(Palette.dim)
                }
                Spacer()
            }
            if !phaser.bpmSync {
                SliderRow(label: "Velocidad", value: bind(\.speed), range: 0...2,
                          text: String(format: "%.2f Hz", phaser.speed))
            }
            let range = phaser.attribute.valueRange
            switch phaser.attribute {
            case .gradient:
                GradientPresets(stops: bind(\.gradient))
            case .movement:
                SliderRow(label: "Pan", value: bind(\.low), range: range, text: phaser.attribute.format(phaser.low))
                SliderRow(label: "Tilt", value: bind(\.high), range: range, text: phaser.attribute.format(phaser.high))
            default:
                let circle = phaser.attribute == .targetCircle
                SliderRow(label: circle ? "Radio mín" : "Desde", value: bind(\.low), range: range,
                          text: phaser.attribute.format(phaser.low))
                SliderRow(label: circle ? "Radio máx" : "Hasta", value: bind(\.high), range: range,
                          text: phaser.attribute.format(phaser.high))
            }
            if phaser.attribute == .targetCircle {
                Picker("Marcador", selection: Binding(get: { phaser.marker ?? Marker.mainID },
                                                      set: { v in update { $0.marker = v } })) {
                    ForEach(host.runner.show.markers) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.menu)
            }
            SliderRow(label: "Spread", value: bind(\.spread), range: 0...720, text: "\(Int(phaser.spread))°")
            HStack(spacing: 16) {
                Stepper("Alas: \(phaser.wings)", value: bind(\.wings), in: 1...8).fixedSize()
                Toggle("Invertir", isOn: bind(\.invert)).fixedSize()
                if phaser.attribute.worksPerCell {
                    Toggle("Por celda", isOn: bind(\.perCell)).fixedSize()
                }
            }
            EffectFixtureButtons(count: phaser.fixtureIDs.count,
                                 useSelection: { host.edit { r in
                                     let ids = r.selectionOrder
                                     if !ids.isEmpty { r.updatePhaser(phaser.id) { $0.fixtureIDs = ids } }
                                 } },
                                 select: { host.edit { $0.select(phaser.fixtureIDs) } },
                                 order: { o in host.edit { r in
                                     let ids = r.ordered(phaser.fixtureIDs, by: o)
                                     r.updatePhaser(phaser.id) { $0.fixtureIDs = ids }
                                 } },
                                 delete: { host.edit { $0.deletePhaser(phaser.id) } })
        }
    }

    private func update(_ change: (inout Phaser) -> Void) {
        host.edit { $0.updatePhaser(phaser.id, change) }
    }

    private func bind<T>(_ key: WritableKeyPath<Phaser, T>) -> Binding<T> {
        Binding(get: { (host.runner.show.phasers.first { $0.id == phaser.id } ?? phaser)[keyPath: key] },
                set: { v in update { $0[keyPath: key] = v } })
    }
}

/// Fixture count and the buttons every effect card has.
private struct EffectFixtureButtons: View {
    let count: Int
    let useSelection: () -> Void
    let select: () -> Void
    let order: (FixtureOrder) -> Void
    let delete: () -> Void
    @Environment(FotonLink.self) private var link

    var body: some View {
        HStack {
            Text("\(count) luminarias").font(.caption).foregroundStyle(Palette.dim)
            Spacer()
            Button("Usar selección", action: useSelection).disabled(link.status.selectionCount == 0)
            Button("Seleccionar", action: select)
            Menu("Orden") {
                ForEach(FixtureOrder.allCases.filter { !$0.usesViewer }, id: \.self) { o in
                    Button(o.rawValue) { order(o) }
                }
            }
            Button(role: .destructive, action: delete) { Image(systemName: "trash") }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

// MARK: - Pixel patterns (pixel mapping)

struct PatternsTab: View {
    @Environment(ShowHost.self) private var host
    @Environment(FotonLink.self) private var link

    var body: some View {
        if link.mode != .show {
            EditOnlyInShowMode(what: "los patrones de píxeles")
        } else {
            let _ = host.revision
            let patterns = host.runner.show.patterns
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    SelectionHint()
                    Spacer()
                    Menu {
                        ForEach(PixelPatternKind.allCases, id: \.self) { k in
                            Button(k.rawValue) { host.edit { $0.addPattern(k) } }
                        }
                    } label: {
                        Label("Nuevo", systemImage: "plus.circle.fill").font(.headline)
                    }
                    .disabled(link.status.selectionCount == 0)
                }
                .buttonStyle(.bordered)
                if patterns.isEmpty {
                    ContentUnavailableView("Sin patrones", systemImage: "square.grid.3x3.fill",
                                           description: Text("Selecciona barras, tiras LED, strobes o paneles y crea uno con Nuevo: barras, ola, plasma, fuego, destellos…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 540), spacing: 12)], spacing: 12) {
                            ForEach(patterns) { PatternCard(effect: $0) }
                        }
                    }
                }
            }
        }
    }
}

private struct PatternCard: View {
    @Environment(ShowHost.self) private var host
    let effect: PixelEffect

    var body: some View {
        let k = effect.pattern
        EffectCard(running: effect.running) {
            HStack {
                TextField("Nombre", text: bind(\.name)).font(.headline)
                Toggle("", isOn: bind(\.running)).labelsHidden().tint(Palette.go)
            }
            HStack {
                Picker("Patrón", selection: bind(\.pattern)) {
                    ForEach(PixelPatternKind.allCases, id: \.self) { Text($0.rawValue) }
                }
                Picker("Salida", selection: bind(\.output)) {
                    ForEach(PixelOutput.allCases, id: \.self) { Text($0.rawValue) }
                }
                Picker("Vista", selection: bind(\.view)) {
                    ForEach(PixelView.allCases, id: \.self) { Text($0.rawValue) }
                }
                Spacer()
            }
            .pickerStyle(.menu)
            HStack(spacing: 16) {
                Toggle("BPM", isOn: bind(\.bpmSync)).fixedSize()
                if effect.bpmSync {
                    Picker("", selection: bind(\.beatsPerCycle)) {
                        ForEach(beatChoices, id: \.self) { Text(beatsLabel($0)).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                Toggle("Invertir", isOn: bind(\.invert)).fixedSize()
                Stepper(effect.columns == 0 ? "Columnas: auto" : "Columnas: \(effect.columns)",
                        value: bind(\.columns), in: 0...64).fixedSize()
                Spacer()
            }
            if !effect.bpmSync {
                SliderRow(label: "Velocidad", value: bind(\.speed), range: -2...2, text: String(format: "%.2f c/s", effect.speed))
            }
            SliderRow(label: "Escala", value: bind(\.scale), range: 0.25...8, text: String(format: "%.2f×", effect.scale))
            if [.bars, .wipe, .wave, .fire, .colorScroll].contains(k) {
                SliderRow(label: "Ángulo", value: bind(\.angle), range: 0...360, text: "\(Int(effect.angle))°")
            }
            if [.bars, .rings, .spiral, .chase].contains(k) {
                SliderRow(label: "Ancho", value: bind(\.width), range: 0.02...1, text: "\(Int(effect.width * 100)) %")
            }
            if [.bars, .rings, .spiral, .chase, .wipe, .sparkle].contains(k) {
                SliderRow(label: "Suave", value: bind(\.softness), range: 0...1, text: "\(Int(effect.softness * 100)) %")
            }
            if k == .sparkle {
                SliderRow(label: "Densidad", value: bind(\.density), range: 0...1, text: "\(Int(effect.density * 100)) %")
            }
            if [.rings, .spiral].contains(k) {
                SliderRow(label: "Centro X", value: bind(\.centerU), range: 0...1, text: String(format: "%.2f", effect.centerU))
                SliderRow(label: "Centro Y", value: bind(\.centerV), range: 0...1, text: String(format: "%.2f", effect.centerV))
            }
            SliderRow(label: "Nivel", value: bind(\.level), range: 0...1, text: "\(Int(effect.level * 100)) %")
            if effect.output != .dimmer {
                GradientPresets(stops: bind(\.gradient))
            }
            EffectFixtureButtons(count: effect.fixtureIDs.count,
                                 useSelection: { host.edit { r in
                                     let ids = r.selectionOrder
                                     if !ids.isEmpty { r.updatePattern(effect.id) { $0.fixtureIDs = ids } }
                                 } },
                                 select: { host.edit { $0.select(effect.fixtureIDs) } },
                                 order: { o in host.edit { r in
                                     let ids = r.ordered(effect.fixtureIDs, by: o)
                                     r.updatePattern(effect.id) { $0.fixtureIDs = ids }
                                 } },
                                 delete: { host.edit { $0.deletePattern(effect.id) } })
        }
    }

    private func bind<T>(_ key: WritableKeyPath<PixelEffect, T>) -> Binding<T> {
        Binding(get: { (host.runner.show.patterns.first { $0.id == effect.id } ?? effect)[keyPath: key] },
                set: { v in host.edit { $0.updatePattern(effect.id) { $0[keyPath: key] = v } } })
    }
}

// MARK: - Patch

struct PatchTab: View {
    @Environment(ShowHost.self) private var host
    @Environment(FotonLink.self) private var link
    @State private var universe = 1
    @State private var filter = ""

    var body: some View {
        if link.mode != .show {
            EditOnlyInShowMode(what: "el patch")
        } else {
            let _ = host.revision
            let show = host.runner.show
            let conflicts = show.addressConflicts()
            let selected = Set(link.status.selectionCount > 0 ? host.runner.selectionOrder : [])
            let fixtures = show.fixtures
                .filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) || "\($0.number)" == filter }
                .sorted { ($0.number == 0 ? Int.max : $0.number, $0.name) < ($1.number == 0 ? Int.max : $1.number, $1.name) }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    SelectionHint()
                    if !conflicts.isEmpty {
                        Label("\(conflicts.count) solapadas", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Palette.off)
                    }
                    Spacer()
                    Stepper("Universo \(universe)", value: $universe, in: 1...32768).fixedSize()
                    Button("Auto-patch selección") {
                        host.edit { $0.autoPatch($0.selectionOrder, universe: universe) }
                    }
                    .disabled(selected.isEmpty)
                    Button("Despatchar", role: .destructive) {
                        host.edit { $0.unpatch($0.selectionOrder) }
                    }
                    .disabled(selected.isEmpty)
                }
                .buttonStyle(.bordered)
                TextField("Buscar por nombre o número", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 360)
                HStack {
                    Text("#").frame(width: 50, alignment: .leading)
                    Text("Luminaria").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Modo").frame(width: 220, alignment: .leading)
                    Text("Canales").frame(width: 70)
                    Text("Universo").frame(width: 110)
                    Text("Dirección").frame(width: 110)
                }
                .font(.caption.bold()).foregroundStyle(Palette.dim)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(fixtures) { f in
                            PatchRow(fixture: f, conflict: conflicts.contains(f.id), selected: selected.contains(f.id))
                        }
                    }
                }
            }
        }
    }
}

private struct PatchRow: View {
    @Environment(ShowHost.self) private var host
    let fixture: Fixture
    let conflict: Bool
    let selected: Bool

    var body: some View {
        HStack {
            Text(fixture.number > 0 ? "\(fixture.number)" : "—").frame(width: 50, alignment: .leading).monospacedDigit()
            Text(fixture.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text("\(fixture.profile.name) · \(fixture.mode.name)").lineLimit(1).foregroundStyle(Palette.dim)
                .frame(width: 220, alignment: .leading)
            Text("\(fixture.footprint)").monospacedDigit().foregroundStyle(Palette.dim).frame(width: 70)
            TextField("—", value: patch(\.universe), format: .number.grouping(.never))
                .keyboardType(.numberPad).multilineTextAlignment(.center).textFieldStyle(.roundedBorder).frame(width: 110)
            TextField("—", value: patch(\.address), format: .number.grouping(.never))
                .keyboardType(.numberPad).multilineTextAlignment(.center).textFieldStyle(.roundedBorder).frame(width: 110)
                .foregroundStyle(conflict ? Palette.off : (fixture.isPatched ? Palette.text : Palette.flash))
        }
        .padding(.vertical, 4).padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Palette.speed.opacity(0.25) : Palette.well.opacity(0.5)))
        .contentShape(Rectangle())
        // Tap toggles it in the selection (same selection as the plan), for auto-patch and effects.
        .onTapGesture { host.edit { $0.perform(.selectFixture(number: fixture.number, add: true)) } }
    }

    private func patch(_ key: WritableKeyPath<Fixture, Int>) -> Binding<Int> {
        Binding(get: { fixture[keyPath: key] }, set: { v in
            var move = (universe: fixture.universe, address: fixture.address)
            if key == \Fixture.universe { move.universe = v } else { move.address = v }
            host.edit { $0.repatch([fixture.id: move]) }
        })
    }
}

// MARK: - MIDI

/// MIDI controllers (USB, Bluetooth or network MIDI): map from Foton's presets or learn control by control.
struct MIDISection: View {
    @Environment(FotonLink.self) private var link

    var body: some View {
        @Bindable var link = link
        Section {
            Toggle("Recibir MIDI", isOn: $link.midiEnabled)
            if link.midiEnabled {
                LabeledContent("Dispositivos", value: link.midiSources.isEmpty ? "Ninguno" : link.midiSources.joined(separator: ", "))
                Picker("Mapa", selection: Binding(get: { link.midiMap.name }, set: { name in
                    if let map = MIDIMap.presets.first(where: { $0.name == name }) { link.midiMap = map }
                })) {
                    ForEach(MIDIMap.presets, id: \.name) { Text($0.name).tag($0.name) }
                    if !MIDIMap.presets.contains(where: { $0.name == link.midiMap.name }) {
                        Text(link.midiMap.name).tag(link.midiMap.name)
                    }
                }
                Toggle("Luces del controlador (feedback)", isOn: $link.midiMap.feedback)
                if let last = link.lastMIDI { LabeledContent("Último", value: last) }
                NavigationLink("Asignar controles…") { MIDIMappingList() }
            }
        } header: {
            Text("MIDI")
        } footer: {
            Text("Conecta un controlador por USB (adaptador USB-C), Bluetooth o MIDI de red. Funciona en los dos modos. «Asignar controles» aprende cada botón o fader: toca la función y mueve el control.")
        }
    }
}

private struct MIDIMappingList: View {
    @Environment(FotonLink.self) private var link

    var body: some View {
        List {
            if let learning = link.learning {
                Section {
                    HStack {
                        ProgressView()
                        Text("Mueve el control para «\(learning.label)»…")
                        Spacer()
                        Button("Cancelar") { link.learning = nil }
                    }
                }
            }
            Section {
                ForEach(link.status.midiTargets, id: \.self) { target in
                    let trigger = link.midiMap.trigger(for: target)
                    HStack {
                        Text(target.label)
                        Spacer()
                        Text(trigger?.label ?? "—").foregroundStyle(trigger == nil ? Palette.dim : Palette.text)
                        Button(link.learning == target ? "Esperando…" : "Aprender") {
                            link.learning = link.learning == target ? nil : target
                        }
                        .buttonStyle(.bordered)
                        if trigger != nil {
                            Button(role: .destructive) { link.midiMap.clear(target) } label: { Image(systemName: "xmark") }
                                .buttonStyle(.borderless)
                        }
                    }
                }
            } footer: {
                Text("Executors, grupos y presets salen del show actual.")
            }
            Section {
                Button("Volver al mapa estándar", role: .destructive) { link.midiMap = .standard }
            }
        }
        .navigationTitle("Controles MIDI")
        .onAppear { if !link.midiEnabled { link.midiEnabled = true } }
        .onDisappear { link.learning = nil }
    }
}
