import AppKit
import FotonCore
import SwiftUI

/// One executor per cue list: fader (dimmer level, HTP), current cue and GO/Back/Off.
struct PlaybackPanel: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Executors").font(.headline)
                Text("Cada lista de cues corre en su propio executor. El dimmer se mezcla por el más alto (HTP), lo demás lo manda el último en arrancar (LTP).")
                    .font(.caption).foregroundStyle(.secondary)
                Button { controller.addList() } label: { Label("Nueva lista", systemImage: "plus") }
                Spacer(minLength: 0)
            }
            .frame(width: 190, alignment: .leading)
            .padding(12)
            Divider()
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(Array(controller.show.cueLists.enumerated()), id: \.element.id) { n, list in
                        ExecutorStrip(number: n + 1, list: list)
                            // Drag an executor by its name onto another to take that slot.
                            .dropDestination(for: String.self) { items, _ in
                                guard let id = items.first.flatMap(UUID.init(uuidString:)), id != list.id else { return false }
                                controller.moveList(id, to: n)
                                return true
                            }
                    }
                }
                .padding(10)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(minHeight: 150, idealHeight: InspectorView.height, maxHeight: .infinity)
        .background(.background)
    }
}

private struct ExecutorStrip: View {
    @Environment(ShowController.self) private var controller
    let number: Int
    let list: CueList
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        let index = controller.cueIndex(of: list.id)
        let selected = controller.selectedList?.id == list.id
        let level = Binding(get: { controller.level(of: list.id) }, set: { controller.execute(.level($0), on: list.id) })
        VStack(spacing: 6) {
            Button { controller.selectedListID = list.id } label: {
                VStack(spacing: 1) {
                    Text("\(number) \(list.name)").font(.caption.bold()).lineLimit(1)
                    Text(index.flatMap { list.cues[safe: $0] }.map { "\($0.numberText) \($0.name)" } ?? "—")
                        .font(.caption2).foregroundStyle(index == nil ? .secondary : Color.green).lineLimit(1)
                }
                .frame(width: 96)
            }
            .buttonStyle(.plain)
            .draggable(list.id.uuidString) {
                Text("\(number) \(list.name)").font(.caption.bold()).padding(6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary))
            }
            .help("Arrastra el nombre sobre otro executor para cambiarlo de lugar")
            HStack(alignment: .top, spacing: 6) {
                VerticalFader(label: "Nivel", value: level, display: "\(Int((level.wrappedValue * 100).rounded()))%", tint: .yellow)
                    .midiMappable(.execLevel(number))
                VStack(spacing: 6) {
                    Button { controller.execute(.go, on: list.id) } label: { Text("GO").frame(width: 34) }
                        .buttonStyle(.borderedProminent).tint(.green)
                        .midiMappable(.execGo(number))
                    Button { controller.execute(.back, on: list.id) } label: { Image(systemName: "backward.fill").frame(width: 34) }
                        .midiMappable(.execBack(number))
                    Button { controller.execute(.off, on: list.id) } label: { Text("Off").frame(width: 34) }
                        .disabled(index == nil)
                        .midiMappable(.execOff(number))
                }
                .controlSize(.small)
            }
            HStack(spacing: 4) {
                HoldButton(tint: .orange, active: controller.flashing.contains(list.id) && controller.swapping != list.id,
                           onChange: { controller.execute(.flash($0), on: list.id) }) {
                    Text("Flash").font(.caption)
                }
                .help("Nivel al 100% mientras lo mantienes")
                .midiMappable(.execFlash(number))
                HoldButton(tint: .red, active: controller.swapping == list.id, onChange: { controller.execute(.swap($0), on: list.id) }) {
                    Text("Swap").font(.caption)
                }
                .help("Solo este executor mientras lo mantienes")
            }
            if index != nil {
                FadeProgress(listID: list.id).frame(width: 96)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(selected ? 0.9 : 0.35)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : .clear, lineWidth: 1.5))
        .contextMenu {
            Button("Renombrar…") {
                newName = list.name
                renaming = true
            }
            Button("Mover a la izquierda") { controller.moveList(list.id, to: number - 2) }
                .disabled(number == 1)
            Button("Mover a la derecha") { controller.moveList(list.id, to: number) }
                .disabled(number == controller.show.cueLists.count)
            Divider()
            Button("Eliminar lista", role: .destructive) { controller.deleteList(list.id) }
                .disabled(controller.show.cueLists.count < 2)
        }
        .alert("Renombrar lista", isPresented: $renaming) {
            TextField("Nombre", text: $newName)
            Button("Guardar") { controller.renameList(list.id, to: newName) }
            Button("Cancelar", role: .cancel) {}
        }
    }
}

/// Preset pools by feature. Clicking puts a reference in the programmer, so cues stored with it
/// follow later updates of the preset.
struct PresetPanel: View {
    @Environment(ShowController.self) private var controller
    @AppStorage("presetFlashMode") private var flashMode = false

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) {
                Toggle(isOn: $flashMode) { Label("Flash", systemImage: "bolt") }
                    .toggleStyle(.button)
                    .help("Modo flash: el preset se ve solo mientras mantienes su botón, sin tocar el programmer")
                ForEach(FeatureGroup.allCases, id: \.self) { feature in
                    PresetColumn(feature: feature, flashMode: flashMode)
                }
            }
            .padding(10)
        }
        .frame(minHeight: 150, idealHeight: InspectorView.height, maxHeight: .infinity)
        .background(.background)
    }
}

private struct PresetColumn: View {
    @Environment(ShowController.self) private var controller
    let feature: FeatureGroup
    var flashMode = false
    @State private var renaming: Preset?
    @State private var newName = ""

    var body: some View {
        let pool = controller.show.presets(for: feature)
        let referenced = Set(controller.programmer.entries.values.compactMap { $0.presets[feature] })
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(feature.number) \(feature.rawValue)").font(.caption.bold())
                Spacer()
                Button { controller.storePreset(feature) } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .disabled(controller.selection.isEmpty)
                    .help("Guarda el \(feature.rawValue.lowercased()) actual de la selección como preset \(feature.number).\(pool.count + 1)")
            }
            ScrollView {
                VStack(spacing: 4) {
                    if pool.isEmpty {
                        Text("Selecciona y pulsa +").font(.caption2).foregroundStyle(.secondary)
                    }
                    ForEach(Array(pool.enumerated()), id: \.element.id) { n, preset in
                        let label = HStack(spacing: 4) {
                            Text("\(feature.number).\(n + 1)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            Text(preset.name).lineLimit(1)
                            Spacer(minLength: 0)
                            Text("\(preset.values.count)").font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        Group {
                            if flashMode {
                                HoldButton(tint: .orange, active: controller.flashPresets.contains(preset.id),
                                           onChange: { controller.setFlashPreset(preset.id, $0) }) { label }
                            } else {
                                Button { controller.applyPreset(preset.id) } label: { label }
                                    .buttonStyle(.bordered)
                                    .tint(referenced.contains(preset.id) ? .orange : nil)
                            }
                        }
                        .help(flashMode ? "Se ve mientras lo mantienes" : "Aplica a la selección (por referencia)")
                        .midiMappable(.preset(feature.number, n + 1))
                        .contextMenu {
                            Button("Actualizar con la selección") { controller.storePreset(feature, number: n + 1) }
                                .disabled(controller.selection.isEmpty)
                            Button("Renombrar…") {
                                newName = preset.name
                                renaming = preset
                            }
                            Button("Seleccionar sus luminarias") { controller.selection = Set(preset.values.keys) }
                            Divider()
                            Button("Eliminar", role: .destructive) { controller.deletePreset(preset.id) }
                        }
                    }
                }
            }
        }
        .frame(width: 170)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.35)))
        .alert("Renombrar preset", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nombre", text: $newName)
            Button("Guardar") {
                if let renaming { controller.updatePreset(renaming.id) { $0.name = newName } }
            }
            Button("Cancelar", role: .cancel) {}
        }
    }
}

/// Console-style command line with history (↑/↓) and feedback.
struct CommandLineBar: View {
    @Environment(ShowController.self) private var controller
    @State private var text = ""
    @State private var historyIndex: Int?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "chevron.right.2").foregroundStyle(.secondary)
            TextField("Comando: 1 thru 4 at 50 · group 2 preset 4.1 · store cue 3 · goto cue 2 seq 1 · follow marker 2",
                      text: $text)
                .textFieldStyle(.plain)
                .font(.body.monospaced())
                .focused($focused)
                .onSubmit(run)
                .onKeyPress(.upArrow) { step(-1) }
                .onKeyPress(.downArrow) { step(1) }
            if let feedback = controller.commandFeedback {
                Text(feedback.text)
                    .font(.caption)
                    .foregroundStyle(feedback.isError ? Color.red : .secondary)
                    .lineLimit(1)
            }
            Button { run() } label: { Image(systemName: "return") }
                .buttonStyle(.borderless)
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                .help("Ejecutar (Return)")
            Button("?") { showHelp() }.buttonStyle(.borderless).help("Sintaxis de comandos")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .background {
            // ⌘L focuses the command line from anywhere.
            Button("") { focused = true }.keyboardShortcut("l").hidden()
        }
    }

    private func run() {
        controller.runCommand(text)
        text = ""
        historyIndex = nil
        focused = true
    }

    private func step(_ delta: Int) -> KeyPress.Result {
        let history = controller.commandHistory
        guard !history.isEmpty else { return .ignored }
        let next = (historyIndex ?? history.count) + delta
        if next >= history.count {
            historyIndex = nil
            text = ""
        } else {
            historyIndex = max(0, next)
            text = history[historyIndex!]
        }
        return .handled
    }

    private func showHelp() {
        let a = NSAlert()
        a.messageText = "Línea de comandos"
        a.informativeText = """
        Selección: 1 thru 4 · 1 + 3 - 2 · 4 thru 1 (orden invertido) · group 2 · + 5 (añadir)
        Nivel: at 50 · at full · at 0 · at +10 · at -10
        Presets: preset 4.2 (1 Dimmer, 2 Posición, 3 Gobo, 4 Color, 5 Haz, 6 Control)
        Grabar: store · store cue 5 · store cue 2 seq 2 · store preset 4 · store preset 4.3 · store group
        Reproducir: go · back · go seq 2 · goto cue 3 · off · off seq 2
        Marcadores: follow marker 2 · follow off
        Otros: clear · delete cue 3 · delete preset 4.1 · delete group 2
        En español: luminaria 1 hasta 4 en lleno · grabar cue · seguir marcador 2 · borrar cue 3
        Atajo: ⌘L enfoca la línea de comandos. Números de luminaria = posición en el patch.
        """
        a.runModal()
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
