import FotonCore
import SwiftUI

extension ShowController {
    /// Executor flash: full level while held. An executor that was off starts on its first cue and goes off again on release.
    func setFlash(_ id: UUID, _ on: Bool) {
        if on {
            guard !flashing.contains(id) else { return }
            flashing.insert(id)
            if cueIndex(of: id) == nil, let list = list(id), !list.cues.isEmpty {
                fire(list: id, index: 0, fadeOverride: 0)
                flashStarted.insert(id)
            }
        } else {
            flashing.remove(id)
            if flashStarted.remove(id) != nil { off(list: id) }
        }
    }

    /// Swap: flash this executor and take every other executor's dimmer out while held.
    func setSwap(_ id: UUID, _ on: Bool) {
        setFlash(id, on)
        if on {
            swapping = id
        } else if swapping == id {
            swapping = nil
        }
    }

    func setFlashPreset(_ id: UUID, _ on: Bool) {
        if on { flashPresets.insert(id) } else { flashPresets.remove(id) }
    }

    func setStrobe(_ division: BeatDivision?) {
        liveFX.strobe = division
    }

    /// Chase over the selection in selection order (every fixture if nothing is selected).
    func setChase(_ division: BeatDivision?) {
        liveFX.chase = division
        liveFX.chaseFixtures = division == nil ? [] : selectionOrder
    }

    func fxOff() {
        let duty = liveFX.strobeDuty
        liveFX = LiveFX()
        liveFX.strobeDuty = duty
    }
}

/// A button that acts on press and on release (flash, hold-to-strobe…).
struct HoldButton<Label: View>: View {
    var tint: Color = .accentColor
    var active = false
    let onChange: (Bool) -> Void
    @ViewBuilder let label: () -> Label
    @State private var pressed = false

    var body: some View {
        label()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minWidth: 34)
            .background(RoundedRectangle(cornerRadius: 5).fill(pressed || active ? tint.opacity(0.85) : Color.secondary.opacity(0.18)))
            .foregroundStyle(pressed || active ? Color.white : Color.primary)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        onChange(true)
                    }
                    .onEnded { _ in
                        pressed = false
                        onChange(false)
                    }
            )
    }
}

/// Performance effects: strobe, blinder and chase locked to the tempo, plus the automatic build-up and drop.
struct LiveFXPanel: View {
    @Environment(ShowController.self) private var controller
    @State private var latch = false

    private let divisions: [BeatDivision] = [.quarter, .eighth, .sixteenth, .thirtySecond]

    var body: some View {
        @Bindable var controller = controller
        let fx = controller.liveFX
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Toggle("Enclavar", isOn: $latch)
                        .toggleStyle(.switch)
                        .help("Sin enclavar los botones actúan mientras los mantienes; enclavado se quedan puestos hasta volver a pulsar.")
                    Spacer()
                    Text("\(Int(controller.liveBPM.rounded())) BPM").monospacedDigit().foregroundStyle(.secondary)
                    Button("Apagar FX") { controller.fxOff() }
                        .disabled(!fx.isActive)
                }

                row("Strobe") {
                    ForEach(divisions, id: \.self) { d in
                        fxButton(d.label, tint: .white, active: fx.strobe == d) { on in
                            controller.setStrobe(on ? d : (fx.strobe == d || !latch ? nil : fx.strobe))
                        }
                    }
                    Text("Duración").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $controller.liveFX.strobeDuty, in: 0.1...0.8).frame(width: 90)
                }

                row("Blinder") {
                    fxButton("Blinder", tint: .yellow, active: fx.blinder) { controller.liveFX.blinder = $0 }
                    Text("Todo a blanco y lleno").font(.caption).foregroundStyle(.secondary)
                }

                row("Chase") {
                    ForEach(divisions, id: \.self) { d in
                        fxButton(d.label, tint: .orange, active: fx.chase == d) { on in
                            controller.setChase(on ? d : (fx.chase == d || !latch ? nil : fx.chase))
                        }
                    }
                    Text(controller.selection.isEmpty ? "Todas las luminarias" : "\(controller.selection.count) en orden de selección")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Divider()
                Text("Automático con la estructura de la canción (DJ Link)").font(.caption.bold())
                Toggle("Build-up: strobe que acelera en los bloques «Up» hasta el drop", isOn: $controller.show.showlist.autoBuildUp)
                Toggle("Drop: golpe de blinder de un tiempo al entrar el «Chorus»", isOn: $controller.show.showlist.autoDrop)
                Text("También desde la línea de comandos, triggers y reglas de bloque: strobe 16, chase 8, blinder, blinder off, fx off.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(12)
        }
        .background(.background)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption.bold()).frame(width: 56, alignment: .leading)
            content()
        }
    }

    /// Momentary or latched, depending on the switch.
    @ViewBuilder
    private func fxButton(_ title: String, tint: Color, active: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        if latch {
            Button { set(!active) } label: { Text(title).frame(minWidth: 40) }
                .buttonStyle(.bordered)
                .tint(active ? tint : nil)
        } else {
            HoldButton(tint: tint == .white ? .gray : tint, active: active, onChange: { set($0) }) {
                Text(title).font(.callout)
            }
        }
    }
}
