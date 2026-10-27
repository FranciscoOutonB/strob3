import FotonCore
import SwiftUI

/// Cue list with GO/Back plus preset buttons, shown above the spatial bar.
struct CueBar: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        @Bindable var controller = controller
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button(action: controller.go) {
                    Text("GO").font(.headline).frame(width: 54)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .help("Siguiente cue (⌘G)")
                Button(action: controller.back) { Image(systemName: "backward.fill") }
                    .help("Cue anterior (⇧⌘G)")
                let programmed = controller.programmer.fixtureCount
                Button(action: controller.clearProgrammer) {
                    Text(programmed > 0 ? "Clear (\(programmed))" : "Clear").frame(minWidth: 64)
                }
                .tint(programmed > 0 ? .orange : nil)
                .buttonStyle(.borderedProminent)
                .disabled(programmed == 0)
                .help("Suelta los valores del programmer y vuelve lo que reproducen las cues (⌘K)")
                Divider().frame(height: 22)
                chips(controller.cueList, empty: "Sin cues: ajusta el estado y pulsa Grabar cue")
                Button { controller.recordCue() } label: { Label("Grabar cue", systemImage: "record.circle") }
                    .help("Graba todas las luminarias y el objetivo espacial (⌘R)")
            }
            HStack(spacing: 8) {
                Text("Presets").foregroundStyle(.secondary).frame(width: 54 + 16 + 30, alignment: .leading)
                Divider().frame(height: 22)
                chips(controller.presets, empty: "Selecciona luminarias y pulsa Grabar preset")
                Button { controller.recordPreset() } label: { Label("Grabar preset", systemImage: "square.and.arrow.down") }
                    .disabled(controller.selection.isEmpty)
                    .help("Graba solo las luminarias seleccionadas (⇧⌘R)")
                HStack(spacing: 4) {
                    Text("Fade").foregroundStyle(.secondary)
                    TextField("Fade", value: $controller.defaultFadeTime, format: .number.precision(.fractionLength(0...1)))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 44)
                    Text("s").foregroundStyle(.secondary)
                }
                .help("Tiempo de fade para cues nuevas")
            }
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    @ViewBuilder private func chips(_ cues: [Cue], empty: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if cues.isEmpty {
                        Text(empty).font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(cues.enumerated()), id: \.element.id) { index, cue in
                        CueChip(cue: cue, number: index + 1).id(cue.id)
                    }
                }
                .padding(.vertical, 2)
            }
            .onChange(of: controller.currentCueID) { _, id in
                if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct CueChip: View {
    @Environment(ShowController.self) private var controller
    let cue: Cue
    let number: Int
    @State private var editing = false

    var body: some View {
        let isCurrent = controller.currentCueID == cue.id
        let isFading = controller.activeFade?.cue.id == cue.id
        Button { controller.fire(cue.id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if !cue.isPreset { Text("\(number)").font(.caption.bold()).foregroundStyle(.secondary) }
                    Text(cue.name).lineLimit(1)
                }
                Text(cue.isPreset ? "\(cue.entries.count) \(cue.entries.count == 1 ? "luminaria" : "luminarias") · \(formatted(cue.fadeTime))"
                     : formatted(cue.fadeTime) + phaserNote)
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .frame(minWidth: 70, alignment: .leading)
            .overlay(alignment: .bottom) {
                if isFading {
                    ProgressView(value: controller.fadeProgress).progressViewStyle(.linear).offset(y: 6)
                }
            }
        }
        .tint(isCurrent ? .accentColor : nil)
        .buttonStyle(.bordered)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(isCurrent ? Color.accentColor : .clear, lineWidth: 2))
        .contextMenu {
            Button("Editar…") { editing = true }
            Button("Actualizar con el estado actual") { controller.updateCue(cue.id) }
            if isFading { Button("Terminar fade") { controller.finishFade() } }
            if !cue.isPreset {
                Button("Detener phasers en esta cue") { controller.setCueStopsPhasers(cue.id) }
                Divider()
                Button("Mover a la izquierda") { controller.moveCue(cue.id, by: -1) }
                Button("Mover a la derecha") { controller.moveCue(cue.id, by: 1) }
            }
            Divider()
            Button("Eliminar", role: .destructive) { controller.deleteCue(cue.id) }
        }
        .popover(isPresented: $editing) { CueEditor(cue: cue) }
    }

    private var phaserNote: String {
        guard let phasers = cue.phasers else { return "" }
        return phasers.isEmpty ? " · sin fx" : " · \(phasers.count) fx"
    }

    private func formatted(_ seconds: Double) -> String {
        seconds == 0 ? "corte" : "\(seconds.formatted(.number.precision(.fractionLength(0...1)))) s"
    }
}

private struct CueEditor: View {
    @Environment(ShowController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    let cue: Cue
    @State private var name = ""
    @State private var fade = 0.0

    var body: some View {
        Form {
            TextField("Nombre", text: $name)
            TextField("Fade (s)", value: $fade, format: .number.precision(.fractionLength(0...2)))
            Text(cue.isPreset ? "Preset con \(cue.entries.count) luminarias" : "Cue completa con objetivo espacial")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Guardar") {
                    controller.updateCueProperties(cue.id, name: name, fadeTime: fade)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 260)
        .onAppear {
            name = cue.name
            fade = cue.fadeTime
        }
    }
}
