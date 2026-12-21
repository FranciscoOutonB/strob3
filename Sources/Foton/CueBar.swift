import FotonCore
import SwiftUI

/// Selected cue list: GO/Back/Off, Clear, the cues with their timing, and Store.
struct CueBar: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        @Bindable var controller = controller
        let lists = controller.show.cueLists
        let list = controller.selectedList
        HStack(spacing: 8) {
            Button { controller.perform(.go(list: nil)) } label: {
                Text("GO").font(.headline).frame(width: 54)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .help("Siguiente cue de la lista seleccionada (⌘G)")
            .midiMappable(.go)
            Button { controller.perform(.back(list: nil)) } label: { Image(systemName: "backward.fill") }
                .help("Cue anterior (⇧⌘G)")
                .midiMappable(.back)
            Button("Off") { controller.perform(.off(list: nil)) }
                .help("Suelta la lista seleccionada")
                .midiMappable(.off)
            let programmed = controller.programmer.fixtureCount
            Button { controller.perform(.clear) } label: {
                Text(programmed > 0 ? "Clear (\(programmed))" : "Clear").frame(minWidth: 64)
            }
            .tint(programmed > 0 ? .orange : nil)
            .buttonStyle(.borderedProminent)
            .disabled(programmed == 0)
            .help("Suelta los valores del programmer y vuelve lo que reproducen las cues (⌘K)")
            .midiMappable(.clear)
            Toggle(isOn: Binding(get: { controller.highlight }, set: { controller.perform(.highlight($0)) })) { Text("Highlight") }
                .toggleStyle(.button)
                .tint(.yellow)
                .help("La selección a full, blanco y abierta mientras esté activo (⇧⌘H). Con ⌘] / ⌘[ recorres una a una.")
                .midiMappable(.highlight)
            Button("Locate") { controller.locate() }
                .help("Pone la selección a full, blanco, abierta y en home, en el programmer (⇧⌘L)")
                .disabled(controller.selection.isEmpty)
            Divider().frame(height: 22)
            Picker("Lista", selection: Binding(get: { list?.id }, set: { controller.selectedListID = $0 })) {
                ForEach(Array(lists.enumerated()), id: \.element.id) { n, l in
                    Text("\(n + 1) \(l.name)").tag(Optional(l.id))
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("Lista sobre la que actúan GO y Grabar cue")
            if let list {
                CueChips(list: list)
            }
            Button { controller.storeCue() } label: { Label("Grabar cue", systemImage: "record.circle") }
                .help("Graba el programmer como cue después de la actual (⌘R). Solo guarda lo que cambiaste: tracking.")
            HStack(spacing: 4) {
                Text("Fade").foregroundStyle(.secondary)
                TextField("Fade", value: $controller.defaultFadeTime, format: .number.precision(.fractionLength(0...1)))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 44)
                Text("s").foregroundStyle(.secondary)
            }
            .help("Tiempo de fade para cues nuevas")
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

private struct CueChips: View {
    @Environment(ShowController.self) private var controller
    let list: CueList

    var body: some View {
        let current = controller.cueIndex(of: list.id)
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if list.cues.isEmpty {
                        Text("Sin cues: cambia algo (queda en el programmer) y pulsa Grabar cue")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(list.cues.enumerated()), id: \.element.id) { index, cue in
                        CueChip(list: list, cue: cue, index: index, isCurrent: current == index).id(cue.id)
                    }
                }
                .padding(.vertical, 2)
            }
            .onChange(of: current) { _, index in
                if let index, list.cues.indices.contains(index) {
                    withAnimation { proxy.scrollTo(list.cues[index].id, anchor: .center) }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct CueChip: View {
    @Environment(ShowController.self) private var controller
    let list: CueList
    let cue: Cue
    let index: Int
    let isCurrent: Bool
    @State private var editing = false

    var body: some View {
        Button { controller.execute(.fire(index: index), on: list.id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(cue.numberText).font(.caption.bold()).foregroundStyle(.secondary)
                    Text(cue.name).lineLimit(1)
                }
                Text(summary).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(minWidth: 80, alignment: .leading)
            .overlay(alignment: .bottom) {
                if isCurrent {
                    FadeProgress(listID: list.id).offset(y: 6)
                }
            }
        }
        .tint(isCurrent ? .accentColor : nil)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(isCurrent ? Color.accentColor : .clear, lineWidth: 2))
        .contextMenu {
            Button("Editar tiempos…") { editing = true }
            Button("Actualizar con el programmer") { controller.mergeProgrammer(into: cue.id, list: list.id) }
                .disabled(controller.programmer.isEmpty)
            Button("Detener phasers en esta cue") { controller.updateCue(list: list.id, cue: cue.id) { $0.phasers = [] } }
            Divider()
            Button("Mover a la izquierda") { controller.moveCue(list: list.id, cue: cue.id, by: -1) }
            Button("Mover a la derecha") { controller.moveCue(list: list.id, cue: cue.id, by: 1) }
            Divider()
            Button("Eliminar", role: .destructive) { controller.deleteCue(list: list.id, cue: cue.id) }
        }
        .popover(isPresented: $editing) { CueEditor(list: list, cue: cue) }
    }

    private var summary: String {
        var parts = [cue.fade == 0 ? "corte" : "\(format(cue.fade)) s"]
        if cue.delay > 0 { parts.append("d \(format(cue.delay))") }
        if cue.spread > 0 { parts.append("fan \(format(cue.spread))") }
        if !cue.featureTiming.isEmpty { parts.append("⏱") }
        if let phasers = cue.phasers { parts.append(phasers.isEmpty ? "sin fx" : "\(phasers.count) fx") }
        return parts.joined(separator: " · ")
    }

    private func format(_ seconds: Double) -> String {
        seconds.formatted(.number.precision(.fractionLength(0...1)))
    }
}

/// Name and timing of a cue: base fade/delay, spread across fixtures, and per-feature overrides.
private struct CueEditor: View {
    @Environment(ShowController.self) private var controller
    let list: CueList
    let cue: Cue

    var body: some View {
        let current = controller.list(list.id)?.cues.first { $0.id == cue.id } ?? cue
        Form {
            TextField("Nombre", text: bind(\.name, current))
            Section("Tiempos") {
                number("Fade (s)", bind(\.fade, current))
                number("Delay (s)", bind(\.delay, current))
                number("Fan / spread (s)", bind(\.spread, current))
                    .help("Reparte el delay entre las luminarias en el orden en que se grabaron")
            }
            Section("Por feature (vacío = usa el de la cue)") {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow {
                        Text("")
                        Text("Fade").foregroundStyle(.secondary)
                        Text("Delay").foregroundStyle(.secondary)
                    }
                    ForEach(FeatureGroup.allCases, id: \.self) { feature in
                        GridRow {
                            Text(feature.rawValue)
                            optional(feature, \.fade, current)
                            optional(feature, \.delay, current)
                        }
                    }
                }
            }
            Text("\(current.values.count) luminarias con cambios · tracking: lo demás viene de cues anteriores")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 340)
    }

    private func bind<T>(_ key: WritableKeyPath<Cue, T>, _ current: Cue) -> Binding<T> {
        Binding(get: { current[keyPath: key] },
                set: { v in controller.updateCue(list: list.id, cue: cue.id) { $0[keyPath: key] = v } })
    }

    private func number(_ label: String, _ value: Binding<Double>) -> some View {
        TextField(label, value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = max(0, $0) }),
                  format: .number.precision(.fractionLength(0...2)))
    }

    private func optional(_ feature: FeatureGroup, _ key: WritableKeyPath<CueTiming, Double?>, _ current: Cue) -> some View {
        TextField("—", value: Binding<Double?>(
            get: { current.featureTiming[feature]?[keyPath: key] },
            set: { v in
                controller.updateCue(list: list.id, cue: cue.id) { c in
                    var t = c.featureTiming[feature] ?? CueTiming()
                    t[keyPath: key] = v.map { max(0, $0) }
                    c.featureTiming[feature] = (t.fade == nil && t.delay == nil) ? nil : t
                }
            }), format: .number.precision(.fractionLength(0...2)))
            .textFieldStyle(.roundedBorder)
            .frame(width: 70)
    }
}
