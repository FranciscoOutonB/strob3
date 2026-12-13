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

    /// Chase over the selection in selection order (every fixture if nothing is selected). With FX groups
    /// chosen, it runs over those groups in their stored order instead.
    func setChase(_ division: BeatDivision?) {
        liveFX.chase = division
        liveFX.chaseFixtures = division == nil || !fxGroups.isEmpty ? [] : selectionOrder
    }

    /// Fixtures of the chosen FX groups, in group order (nil = every fixture).
    var fxTargetOrder: [UUID]? {
        guard !fxGroups.isEmpty else { return nil }
        var seen = Set<UUID>()
        return show.groups.filter { fxGroups.contains($0.id) }.flatMap(\.fixtureIDs).filter { seen.insert($0).inserted }
    }

    func toggleFXGroup(_ id: UUID) {
        if fxGroups.contains(id) { fxGroups.remove(id) } else { fxGroups.insert(id) }
        if liveFX.chase != nil { liveFX.chaseFixtures = fxGroups.isEmpty ? selectionOrder : [] }
    }

    /// The FX limited to the chosen groups; a chase without its own order follows the groups' order.
    func scoped(_ fx: LiveFX) -> LiveFX {
        guard let order = fxTargetOrder else { return fx }
        var fx = fx
        fx.targets = Set(order)
        if fx.chaseFixtures.isEmpty { fx.chaseFixtures = order }
        return fx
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

/// Performance effects locked to the tempo, laid out as columns of pads that fill the drawer:
/// strobe, chase (with its direction), pulse, sparkle, color and hits (blinder, blackout).
struct LiveFXPanel: View {
    @Environment(ShowController.self) private var controller
    @State private var latch = false

    private let divisions: [BeatDivision] = [.quarter, .eighth, .sixteenth, .thirtySecond]

    var body: some View {
        @Bindable var controller = controller
        let fx = controller.liveFX
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("Enclavar", isOn: $latch)
                    .toggleStyle(.switch)
                    .help("Sin enclavar los botones actúan mientras los mantienes; enclavado se quedan puestos hasta volver a pulsar.")
                Divider().frame(height: 20)
                scope
                Spacer(minLength: 8)
                LiveBPMLabel()
                Button { controller.fxOff() } label: { Text("Apagar FX").padding(.horizontal, 6) }
                    .controlSize(.large)
                    .disabled(!fx.isActive)
                    .help("Apaga todos los FX. También: fx off, strobe 16, chase 8, pulso 4, sparkle 8, corte, fxcolor rojo…")
            }

            HStack(alignment: .top, spacing: 8) {
                column("Strobe", .white) {
                    ForEach(divisions, id: \.self) { d in
                        let strobe = pad(d.label, .gray, fx.strobe == d) { controller.setStrobe(next($0, d, fx.strobe)) }
                        if d == .sixteenth { strobe.midiMappable(.strobe) } else { strobe }
                    }
                    slider("Duración", $controller.liveFX.strobeDuty, 0.1...0.8)
                }
                column("Chase", .orange) {
                    ForEach(divisions, id: \.self) { d in
                        let chase = pad(d.label, .orange, fx.chase == d) { controller.setChase(next($0, d, fx.chase)) }
                        if d == .eighth { chase.midiMappable(.chase) } else { chase }
                    }
                    direction(fx.chasePattern)
                }
                column("Pulso", .pink) {
                    ForEach([BeatDivision.half, .quarter, .eighth, .sixteenth], id: \.self) { d in
                        let pulse = pad(d.label, .pink, fx.pulse == d) { controller.liveFX.pulse = next($0, d, fx.pulse) }
                        if d == .quarter { pulse.midiMappable(.pulse) } else { pulse }
                    }
                }
                column("Sparkle", .cyan) {
                    ForEach(divisions, id: \.self) { d in
                        let sparkle = pad(d.label, .cyan, fx.sparkle == d) { controller.liveFX.sparkle = next($0, d, fx.sparkle) }
                        if d == .eighth { sparkle.midiMappable(.sparkle) } else { sparkle }
                    }
                    slider("Cantidad", $controller.liveFX.sparkleDensity, 0.1...0.8)
                }
                column("Color", .purple) {
                    Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                        ForEach(0..<3) { r in
                            GridRow {
                                ForEach(FlashColor.allCases[(r * 2)..<(r * 2 + 2)], id: \.self) { c in
                                    pad(c.title, c.tint, fx.colorFlash == c) { controller.liveFX.colorFlash = next($0, c, fx.colorFlash) }
                                        .midiMappable(.colorFlash(c))
                                }
                            }
                        }
                    }
                }
                column("Golpes", .yellow) {
                    pad("Blinder", .yellow, fx.blinder) { controller.liveFX.blinder = $0 }
                        .midiMappable(.blinder)
                        .help("Todo a blanco y lleno")
                    pad("Blackout", .red, fx.kill) { controller.liveFX.kill = $0 }
                        .midiMappable(.kill)
                        .help("A negro lo que esté en «Aplica a» (el blackout general sigue en ⌘B)")
                }
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 16) {
                Text("Con DJ Link:").font(.caption.bold()).foregroundStyle(.secondary)
                Toggle("Build-up (strobe que acelera en «Up»)", isOn: $controller.show.showlist.autoBuildUp)
                Toggle("Drop (blinder al entrar el «Chorus»)", isOn: $controller.show.showlist.autoDrop)
            }
            .font(.caption)
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background)
    }

    /// Which fixtures the FX act on: everything, or the chosen groups.
    private var scope: some View {
        HStack(spacing: 6) {
            Text("Aplica a").font(.caption.bold()).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    chip("Todo", controller.fxGroups.isEmpty) { controller.fxGroups = [] }
                    ForEach(controller.show.groups) { group in
                        chip(group.name, controller.fxGroups.contains(group.id)) { controller.toggleFXGroup(group.id) }
                    }
                }
            }
        }
        .help("Clic en grupos para limitar los FX a ellos (puedes elegir varios). «Todo» los aplica a todas las luminarias.")
    }

    private func chip(_ title: String, _ on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).padding(.horizontal, 4) }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .tint(on ? .accentColor : nil)
    }

    /// Chase direction: one tap, it changes at once even while the chase runs.
    private func direction(_ current: ChasePattern) -> some View {
        HStack(spacing: 3) {
            ForEach(ChasePattern.allCases, id: \.self) { p in
                Button { controller.liveFX.chasePattern = p } label: {
                    Image(systemName: p.symbol).frame(maxWidth: .infinity, minHeight: 26)
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 5).fill(p == current ? Color.orange.opacity(0.85) : Color.secondary.opacity(0.18)))
                .foregroundStyle(p == current ? Color.white : Color.primary)
                .help(Self.directionHelp[p] ?? "")
            }
        }
    }

    private static let directionHelp: [ChasePattern: String] = [
        .forward: "Uno tras otro, del primero al último",
        .backward: "Uno tras otro, del último al primero",
        .bounce: "Ida y vuelta",
        .oddEven: "Pares e impares alternados",
        .wave: "Ola suave de lado a lado",
    ]

    private func column<Content: View>(_ title: String, _ tint: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.bold()).foregroundStyle(tint == .white ? Color.primary : tint)
            content()
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.35)))
    }

    private func slider(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Slider(value: value, in: range).controlSize(.mini)
        }
    }

    /// Value for a held or latched button: pressing sets it; releasing turns it off unless latched to another.
    private func next<T: Equatable>(_ on: Bool, _ value: T, _ current: T?) -> T? {
        on ? value : (current == value || !latch ? nil : current)
    }

    /// A pad that fills its column: held, or a toggle when latched.
    private func pad(_ title: String, _ tint: Color, _ active: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        FXPad(title: title, tint: tint, active: active, latch: latch, set: set)
    }
}

/// Big FX button. Unlatched it acts while held (on press and release); latched a press toggles it.
struct FXPad: View {
    let title: String
    let tint: Color
    let active: Bool
    let latch: Bool
    let set: (Bool) -> Void
    @State private var pressed = false

    var body: some View {
        let lit = active || (pressed && !latch)
        Text(title)
            .font(.callout.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 64)
            .background(RoundedRectangle(cornerRadius: 6).fill(lit ? tint.opacity(0.85) : Color.secondary.opacity(0.18)))
            .foregroundStyle(lit ? (tint == .white || tint == .yellow || tint == .cyan ? Color.black : .white) : .primary)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        set(latch ? !active : true)
                    }
                    .onEnded { _ in
                        pressed = false
                        if !latch { set(false) }
                    }
            )
    }
}

/// Show tempo as text. Its own view: the tempo is read at UI rate, and only this label should redraw with it.
struct LiveBPMLabel: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        Text("\(Int(controller.liveBPM.rounded())) BPM").monospacedDigit().foregroundStyle(.secondary)
    }
}

/// Fade bar of a cue list, hidden when no fade is running. Its own view so the executor or cue chip around it
/// doesn't redraw at UI rate.
struct FadeProgress: View {
    @Environment(ShowController.self) private var controller
    let listID: UUID

    var body: some View {
        let progress = controller.progress(of: listID)
        if progress < 1 {
            ProgressView(value: progress).progressViewStyle(.linear)
        }
    }
}

extension FlashColor {
    var tint: Color {
        switch self {
        case .red: .red
        case .green: .green
        case .blue: .blue
        case .amber: .orange
        case .white: .white
        case .uv: .purple
        }
    }
}
