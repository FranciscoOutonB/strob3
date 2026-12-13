import CoreMIDI
import Foundation
import FotonCore
import Observation
import SwiftUI

/// Something a controller can do on a deck (or on the mixer, deck 0).
enum DeckAction: String, Codable, CaseIterable, Hashable {
    case play, cue, sync, master, reverse, loop4, reloopExit, jumpBack, jumpForward
    case pad1, pad2, pad3, pad4, pad5, pad6, pad7, pad8
    case nudgeBack, nudgeForward, jogTouch, jog, jog2, pitch, volume
    case trim, eqHigh, eqMid, eqLow, filter
    case crossfader, masterLevel

    var label: String {
        switch self {
        case .play: "Play/Pausa"
        case .cue: "CUE"
        case .sync: "Sync"
        case .master: "Master"
        case .reverse: "Reverse"
        case .loop4: "Loop 4 tiempos"
        case .reloopExit: "Reloop/Exit"
        case .jumpBack: "Beat jump atrás"
        case .jumpForward: "Beat jump adelante"
        case .nudgeBack: "Nudge −"
        case .nudgeForward: "Nudge +"
        case .jogTouch: "Jog: tocar (vinilo)"
        case .jog: "Jog: girar (CC relativo)"
        case .jog2: "Jog: girar tocando (2º CC)"
        case .pitch: "Pitch (fader)"
        case .volume: "Fader de canal"
        case .crossfader: "Crossfader"
        case .masterLevel: "Master"
        case .trim: "Trim"
        case .eqHigh: "EQ agudos"
        case .eqMid: "EQ medios"
        case .eqLow: "EQ graves"
        case .filter: "Filtro (color)"
        default: "Pad " + String(UnicodeScalar(UInt8(64 + padNumber!)))
        }
    }

    var padNumber: Int? {
        switch self {
        case .pad1: 1
        case .pad2: 2
        case .pad3: 3
        case .pad4: 4
        case .pad5: 5
        case .pad6: 6
        case .pad7: 7
        case .pad8: 8
        default: nil
        }
    }

    var isContinuous: Bool {
        [.pitch, .volume, .crossfader, .jog, .jog2, .trim, .eqHigh, .eqMid, .eqLow, .filter, .masterLevel].contains(self)
    }
    var isMomentary: Bool { [.cue, .nudgeBack, .nudgeForward, .jogTouch].contains(self) }

    static let mixerActions: [DeckAction] = [.crossfader, .masterLevel]
    static let deckActions = allCases.filter { !mixerActions.contains($0) }
}

struct ControlBinding: Codable, Hashable, Identifiable {
    var deck: Int
    var action: DeckAction
    var trigger: MIDITrigger?
    var id: String { "\(deck)-\(action.rawValue)" }
}

/// Controller mapping for the virtual decks, with MIDI learn.
@MainActor @Observable
final class MIDIControl {
    weak var rig: DeckRig?
    var enabled = UserDefaults.standard.bool(forKey: "midiEnabled") {
        didSet { UserDefaults.standard.set(enabled, forKey: "midiEnabled"); input.setEnabled(enabled) }
    }
    private(set) var bindings: [ControlBinding] = MIDIControl.loadBindings() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(bindings), forKey: "midiBindings") }
    }
    var learning: (deck: Int, action: DeckAction)?
    /// Map mode (⌘⇧M): every mappable control shows its assignment; click one, then move a control.
    var mapMode = false {
        didSet {
            if mapMode && !enabled { enabled = true }
            if !mapMode { learning = nil }
        }
    }

    func isLearning(_ deck: Int, _ action: DeckAction) -> Bool {
        learning.map { $0.deck == deck && $0.action == action } ?? false
    }
    private(set) var sources: [String] = []
    private(set) var lastEvent: String?

    /// Light the controller's buttons with the decks' state.
    var feedback = UserDefaults.standard.object(forKey: "midiFeedback") as? Bool ?? true {
        didSet { UserDefaults.standard.set(feedback, forKey: "midiFeedback"); lit = [:] }
    }
    private(set) var presetName: String?

    @ObservationIgnored private let input = ControllerInput()
    @ObservationIgnored private let output = ControllerOutput()
    @ObservationIgnored private var lit: [String: Bool] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var jogRelease: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var jogTouched: Set<Int> = []

    init() {
        input.onEvent = { [weak self] e in self?.handle(e) }
        input.onSources = { [weak self] names in self?.sources = names }
        input.setEnabled(enabled)
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendFeedback() }
        }
    }

    // MARK: Feedback

    /// Whether a button should be lit for its deck's state.
    private func isLit(_ b: ControlBinding, _ rig: DeckRig) -> Bool? {
        let n = b.deck
        guard let d = rig.deck(n) else { return nil }
        switch b.action {
        case .play: return d.playing && !rig.previewing.contains(n)
        case .cue: return rig.previewing.contains(n) || (!d.playing && rig.cuePoints[n].map { abs($0 - rig.position(n)) < 30 } == true)
        case .sync: return rig.syncing.contains(n)
        case .master: return rig.sim.masterDeck == n
        case .reverse: return d.reverse
        case .loop4, .reloopExit: return d.looping
        default:
            if let pad = b.action.padNumber { return rig.hotCue(n, pad: pad) != nil }
            return nil
        }
    }

    private func sendFeedback() {
        guard enabled, feedback, let rig else { return }
        for b in bindings {
            guard let t = b.trigger, t.kind == .note, let on = isLit(b, rig), lit[b.id] != on else { continue }
            lit[b.id] = on
            output.send([0x90 | UInt8((t.channel - 1) & 0x0F), UInt8(t.number & 0x7F), on ? 0x7F : 0x00])
        }
    }

    // MARK: Presets

    /// Pioneer DDJ-400 / DDJ-FLX4, from Pioneer's MIDI message list (decks 1–2; pads in Hot Cue mode).
    static var ddj400: [ControlBinding] {
        var list: [ControlBinding] = [ControlBinding(deck: 0, action: .crossfader, trigger: MIDITrigger(.controller, channel: 7, number: 0x1F))]
        for deck in 1...2 {
            func note(_ action: DeckAction, _ number: Int, channel: Int? = nil) -> ControlBinding {
                ControlBinding(deck: deck, action: action, trigger: MIDITrigger(.note, channel: channel ?? deck, number: number))
            }
            func cc(_ action: DeckAction, _ number: Int) -> ControlBinding {
                ControlBinding(deck: deck, action: action, trigger: MIDITrigger(.controller, channel: deck, number: number))
            }
            list += [
                note(.play, 0x0B), note(.cue, 0x0C), note(.sync, 0x58), note(.jogTouch, 0x36),
                note(.loop4, 0x14), note(.reloopExit, 0x4D),
                cc(.jog, 0x21), cc(.jog2, 0x22), cc(.pitch, 0x00), cc(.volume, 0x13),
            ]
            let padChannel = deck == 1 ? 8 : 10
            for (i, action) in [DeckAction.pad1, .pad2, .pad3, .pad4, .pad5, .pad6, .pad7, .pad8].enumerated() {
                list.append(note(action, i, channel: padChannel))
            }
        }
        return list
    }

    func loadPreset(_ name: String, _ preset: [ControlBinding]) {
        bindings = preset
        presetName = name
        lit = [:]
    }

    private static func loadBindings() -> [ControlBinding] {
        guard let data = UserDefaults.standard.data(forKey: "midiBindings"),
              let saved = try? JSONDecoder().decode([ControlBinding].self, from: data) else { return [] }
        return saved
    }

    func trigger(deck: Int, _ action: DeckAction) -> MIDITrigger? {
        bindings.first { $0.deck == deck && $0.action == action }?.trigger
    }

    func clear(deck: Int, _ action: DeckAction) {
        bindings.removeAll { $0.deck == deck && $0.action == action }
    }

    func clearAll() {
        bindings = []
    }

    private func handle(_ e: MIDIEvent) {
        lastEvent = "\(e.kind == .controlChange ? "CC" : "Nota") \(e.number) = \(e.value) · canal \(e.channel)"
        if let (deck, action) = learning, e.kind != .noteOff {
            let trigger = MIDITrigger(e.kind == .controlChange ? .controller : .note, channel: e.channel, number: e.number)
            var list = bindings.filter { $0.trigger != trigger && !($0.deck == deck && $0.action == action) }
            list.append(ControlBinding(deck: deck, action: action, trigger: trigger))
            bindings = list
            learning = nil
            return
        }
        guard let rig else { return }
        for b in bindings where b.trigger?.matches(e) == true {
            perform(b, e, rig)
        }
    }

    private func perform(_ b: ControlBinding, _ e: MIDIEvent, _ rig: DeckRig) {
        let n = b.deck
        let pressed = e.kind == .noteOn || (e.kind == .controlChange && e.value >= 64)
        let amount = Double(e.value) / 127
        switch b.action {
        case .pitch: rig.setPitch(n, (amount * 2 - 1) * rig.pitchRange)
        case .volume: rig.setVolume(n, amount)
        case .crossfader: rig.setCrossfader(amount * 2 - 1)
        case .masterLevel: rig.setMasterLevel(amount)
        case .trim: rig.setChannel(n) { $0.trim = -24 + amount * 33 }
        case .eqHigh, .eqMid, .eqLow:
            // Centre detent at 64: below it cuts down to kill, above it boosts up to +6 dB.
            let db = e.value < 64 ? -26 + Double(e.value) / 64 * 26 : Double(e.value - 64) / 63 * 6
            rig.setChannel(n) { c in
                switch b.action {
                case .eqHigh: c.high = db
                case .eqMid: c.mid = db
                default: c.low = db
                }
            }
        case .filter: rig.setChannel(n) { $0.filter = abs(e.value - 64) <= 1 ? 0 : amount * 2 - 1 }
        case .jog, .jog2: jog(n, delta: e.value - 64, rig)
        case .cue: if pressed { rig.cueDown(n) } else { rig.cueUp(n) }
        case .nudgeBack: rig.nudge(n, pressed ? -4 : 0)
        case .nudgeForward: rig.nudge(n, pressed ? 4 : 0)
        case .jogTouch:
            if pressed && rig.isVinyl(n) {
                jogTouched.insert(n)
                rig.touchJog(n)
            } else if !pressed, jogTouched.remove(n) != nil {
                rig.releaseJog(n)
            }
        default:
            guard pressed else { return }
            switch b.action {
            case .play: rig.togglePlay(n)
            case .sync: rig.toggleSync(n)
            case .master: rig.setMaster(n)
            case .reverse: rig.toggleReverse(n)
            case .loop4: if rig.deck(n)?.looping == true { rig.reloopExit(n) } else { rig.beatLoop(n, beats: 4) }
            case .reloopExit: rig.reloopExit(n)
            case .jumpBack: rig.jump(n, beats: -Int(rig.jumpBeats[n] ?? 16))
            case .jumpForward: rig.jump(n, beats: Int(rig.jumpBeats[n] ?? 16))
            default: if let pad = b.action.padNumber { rig.pressPad(n, pad) }
            }
        }
    }

    /// Relative jog (64 = still): scratches while touched in vinyl mode, otherwise bends the tempo briefly.
    private func jog(_ n: Int, delta: Int, _ rig: DeckRig) {
        guard delta != 0 else { return }
        if jogTouched.contains(n) {
            rig.scrub(n, toMs: rig.position(n) + Double(delta) * 12)
            return
        }
        rig.nudge(n, max(-16, min(16, Double(delta) * 1.5)))
        jogRelease[n]?.cancel()
        jogRelease[n] = Task { [weak rig] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            rig?.nudge(n, 0)
        }
    }
}

/// Listens to every MIDI source (MIDI 1.0 channel voice messages).
final class ControllerInput: @unchecked Sendable {
    var onEvent: (@MainActor (MIDIEvent) -> Void)?
    var onSources: (@MainActor ([String]) -> Void)?
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var enabled = false

    func setEnabled(_ on: Bool) {
        enabled = on
        if on, client == 0 {
            MIDIClientCreateWithBlock("Foton Decks" as CFString, &client) { [weak self] n in
                if n.pointee.messageID == .msgSetupChanged { DispatchQueue.main.async { self?.connect() } }
            }
            MIDIInputPortCreateWithProtocol(client, "Foton Decks entrada" as CFString, ._1_0, &port) { [weak self] list, _ in
                self?.read(list)
            }
        }
        connect()
    }

    private func connect() {
        var names: [String] = []
        for i in 0..<MIDIGetNumberOfSources() {
            let source = MIDIGetSource(i)
            var name: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &name)
            let n = (name?.takeRetainedValue() as String?) ?? "Fuente \(i + 1)"
            // Foton's own outputs would loop back into us.
            if n == "Foton" { continue }
            names.append(n)
            guard port != 0 else { continue }
            if enabled { MIDIPortConnectSource(port, source, nil) } else { MIDIPortDisconnectSource(port, source) }
        }
        let callback = onSources
        DispatchQueue.main.async { MainActor.assumeIsolated { callback?(names) } }
    }

    private func read(_ list: UnsafePointer<MIDIEventList>) {
        var events: [MIDIEvent] = []
        for packet in list.unsafeSequence() {
            for word in packet.words() where word >> 28 == 0x2 {
                let status = UInt8((word >> 16) & 0xFF), d1 = UInt8((word >> 8) & 0x7F), d2 = UInt8(word & 0x7F)
                if let e = MIDIEvent(status: status, data1: d1, data2: d2) { events.append(e) }
            }
        }
        guard enabled, !events.isEmpty else { return }
        let callback = onEvent
        DispatchQueue.main.async { MainActor.assumeIsolated { for e in events { callback?(e) } } }
    }
}

/// Sends LED feedback to every controller (not to Foton's own virtual port).
final class ControllerOutput: @unchecked Sendable {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()

    init() {
        MIDIClientCreateWithBlock("Foton Decks salida" as CFString, &client, nil)
        MIDIOutputPortCreate(client, "Foton Decks LEDs" as CFString, &port)
    }

    func send(_ bytes: [UInt8]) {
        let words = UMP.words(bytes)
        guard !words.isEmpty else { return }
        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        words.withUnsafeBufferPointer { buf in
            _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, buf.count, buf.baseAddress!)
        }
        for i in 0..<MIDIGetNumberOfDestinations() {
            let dest = MIDIGetDestination(i)
            var name: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(dest, kMIDIPropertyDisplayName, &name)
            if (name?.takeRetainedValue() as String?) == "Foton" { continue }
            MIDISendEventList(port, dest, &list)
        }
    }
}

/// Mapping editor: pick an action, press "Aprender" and move the control.
struct MIDIControlView: View {
    @Environment(DeckRig.self) private var rig
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var midi = rig.midi
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle("Recibir MIDI", isOn: $midi.enabled)
                Toggle("LEDs", isOn: $midi.feedback)
                    .help("Enciende en el controlador los botones según el estado: play, cue, sync, loop, pads con cue…")
                Menu("Preset") {
                    Button("Pioneer DDJ-400 / DDJ-FLX4 (decks 1–2)") { midi.loadPreset("DDJ-400 / DDJ-FLX4", MIDIControl.ddj400) }
                }
                .fixedSize()
                .help("Carga un mapeo listo. Verifica cada control con «Aprender» si algo no responde")
                Spacer()
                Text(midi.sources.isEmpty ? "Ningún controlador" : midi.sources.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let last = midi.lastEvent { Text("Último: \(last)").font(.caption.monospaced()).foregroundStyle(.secondary) }
            if let preset = midi.presetName {
                Text("Preset: \(preset). Pads en modo Hot Cue; el jog lateral empuja el tempo y el superior (tocando, en vinilo) hace scratch.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Form {
                Section("Mixer") {
                    ForEach(DeckAction.mixerActions, id: \.self) { row(deck: 0, $0) }
                }
                ForEach(rig.decks, id: \.number) { d in
                    Section("Deck \(d.number)") {
                        ForEach(DeckAction.deckActions, id: \.self) { row(deck: d.number, $0) }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Borrar todo") { midi.clearAll() }
                Spacer()
                Text("Jog: usa CC relativo (64 = quieto). Con «Jog: tocar» en un deck en vinilo, girar hace scratch.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Listo") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 560, height: 620)
    }

    private func row(deck: Int, _ action: DeckAction) -> some View {
        let midi = rig.midi
        let learning = midi.learning.map { $0.deck == deck && $0.action == action } ?? false
        return HStack {
            Text(action.label)
            Spacer()
            if learning {
                Text("Mueve un control…").foregroundStyle(.orange)
            } else {
                Text(midi.trigger(deck: deck, action)?.label ?? "—").foregroundStyle(.secondary).monospacedDigit()
            }
            Button(learning ? "Cancelar" : "Aprender") { midi.learning = learning ? nil : (deck, action) }
                .disabled(!midi.enabled)
            Button { midi.clear(deck: deck, action) } label: { Image(systemName: "xmark.circle") }
                .buttonStyle(.borderless)
                .disabled(midi.trigger(deck: deck, action) == nil)
        }
    }
}

extension MIDITrigger {
    /// Compact label for map-mode badges: "N60·1", "CC7·2".
    var short: String { (kind == .note ? "N" : "CC") + "\(number)·\(channel)" }
}

/// In map mode, covers a control with its assignment; clicking it waits for a MIDI control to learn.
struct MIDIMappable: ViewModifier {
    @Environment(DeckRig.self) private var rig
    let deck: Int
    let action: DeckAction

    func body(content: Content) -> some View {
        content.overlay {
            if rig.midi.mapMode {
                let midi = rig.midi
                let learning = midi.isLearning(deck, action)
                let trigger = midi.trigger(deck: deck, action)
                let color: Color = learning ? .orange : (trigger == nil ? .blue : .green)
                RoundedRectangle(cornerRadius: 5)
                    .fill(color.opacity(learning ? 0.55 : 0.35))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(color, lineWidth: learning ? 2.5 : 1))
                    .overlay {
                        Text(learning ? "…" : (trigger?.short ?? ""))
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .minimumScaleFactor(0.5)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { midi.learning = learning ? nil : (deck, action) }
                    .contextMenu {
                        Button("Borrar asignación de «\(action.label)»") { midi.clear(deck: deck, action) }
                            .disabled(trigger == nil)
                    }
                    .help("\(action.label)\(deck > 0 ? " · deck \(deck)" : "") — clic y mueve un control del controlador")
            }
        }
    }
}

extension View {
    func midiMappable(_ deck: Int, _ action: DeckAction) -> some View {
        modifier(MIDIMappable(deck: deck, action: action))
    }
}

/// Banner shown while map mode is on.
struct MapModeBanner: View {
    @Environment(DeckRig.self) private var rig

    var body: some View {
        let midi = rig.midi
        HStack(spacing: 10) {
            Image(systemName: "pianokeys")
            if let (deck, action) = midi.learning {
                Text("Mueve el control para «\(action.label)»\(deck > 0 ? " del deck \(deck)" : "")…").bold()
            } else {
                Text("Modo mapeo MIDI: haz clic en un control (azul = libre, verde = asignado) y luego muévelo en tu controlador. Clic derecho borra.")
            }
            Spacer()
            if let last = midi.lastEvent { Text(last).font(.caption.monospaced()).foregroundStyle(.secondary) }
            Button("Salir (⌘⇧M)") { midi.mapMode = false }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.25))
    }
}
