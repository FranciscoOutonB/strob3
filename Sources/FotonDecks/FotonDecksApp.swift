import AppKit
import FotonCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct FotonDecksApp: App {
    @State private var rig: DeckRig

    init() {
        Self.migrateSettings()
        _rig = State(initialValue: DeckRig())
    }

    /// Settings saved before the rename (bundle id com.fran.foton.virtualcdj) carry over once.
    private static func migrateSettings() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "migratedFromVirtualCDJ") else { return }
        if let old = defaults.persistentDomain(forName: "com.fran.foton.virtualcdj") {
            for (key, value) in old where defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
        }
        defaults.set(true, forKey: "migratedFromVirtualCDJ")
    }

    var body: some Scene {
        WindowGroup("STROB3 Decks") {
            RigView()
                .environment(rig)
                .onAppear { KeyboardControl.shared.install(rig) }
                .frame(minWidth: 1000, minHeight: 760)
                .preferredColorScheme(.dark)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("Acerca de STROB3 Decks") {
                    NSApplication.shared.orderFrontStandardAboutPanel(options: [
                        .credits: NSAttributedString(string: ProDJLinkNotice.full,
                                                     attributes: [.font: NSFont.systemFont(ofSize: 10)])
                    ])
                }
            }
            CommandMenu("MIDI") {
                Button(rig.midi.mapMode ? "Salir del modo mapeo" : "Modo mapeo MIDI") { rig.midi.mapMode.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
            }
            CommandMenu("Decks") {
                Button("Acercar waveform") { rig.zoomSeconds = max(1.5, rig.zoomSeconds / 2) }.keyboardShortcut("+")
                Button("Alejar waveform") { rig.zoomSeconds = min(48, rig.zoomSeconds * 2) }.keyboardShortcut("-")
            }
        }
    }
}

struct RigView: View {
    @Environment(DeckRig.self) private var rig
    @AppStorage("showLibrary") private var showLibrary = true
    @State private var showMIDI = false

    var body: some View {
        @Bindable var rig = rig
        VStack(spacing: 0) {
            GeometryReader { geo in
                // Decks share the window width, but never get narrower than a readable minimum.
                let count = CGFloat(max(rig.deckNumbers.count, 1))
                let width = max(470, (geo.size.width - 24 - 10 * count - MixerView.width(for: rig.deckNumbers.count)) / count)
                ScrollView([.horizontal, .vertical]) {
                    HStack(alignment: .top, spacing: 10) {
                        // Decks on both sides of the mixer, like a booth.
                        let decks = rig.deckNumbers
                        let left = decks.prefix((decks.count + 1) / 2), right = decks.dropFirst((decks.count + 1) / 2)
                        ForEach(Array(left), id: \.self) { n in
                            DeckView(number: n).frame(width: width)
                        }
                        MixerView()
                        ForEach(Array(right), id: \.self) { n in
                            DeckView(number: n).frame(width: width)
                        }
                    }
                    .padding(12)
                }
            }
            .frame(minHeight: 560)
            if rig.midi.mapMode { MapModeBanner() }
            CrossfaderBar()
            if showLibrary {
                Divider()
                LibraryView()
                    .frame(minHeight: 180, idealHeight: 240)
            }
            Divider()
            HStack(spacing: 12) {
                Circle().fill(rig.sending && rig.error == nil ? Color.green : (rig.sending ? .orange : .secondary))
                    .frame(width: 8, height: 8)
                if let error = rig.error {
                    Text(error).foregroundStyle(.orange).lineLimit(2)
                } else if rig.sending {
                    Text("Emitiendo Pro DJ Link: \(rig.deckNumbers.count) decks virtuales").foregroundStyle(.secondary)
                } else {
                    Text("Sin emitir").foregroundStyle(.secondary)
                }
                Text(rig.masterSummary).foregroundStyle(.orange).lineLimit(1)
                    .help("Tempo master de la red y último comando recibido (sync / master)")
                Text(ProDJLinkNotice.short).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                Spacer()
                Text(rig.peers.isEmpty ? "Nadie más en la red"
                     : "En la red: " + rig.peers.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .sheet(isPresented: $showMIDI) { MIDIControlView().environment(rig) }
        .toolbar {
            ToolbarItemGroup {
                Picker("Decks", selection: $rig.deckCount) {
                    ForEach(1...4, id: \.self) { Text("\($0) deck\($0 == 1 ? "" : "s")").tag($0) }
                }
                .fixedSize()
                Picker("Interfaz", selection: Binding(get: { rig.interfaceName ?? rig.interfaces.first?.name },
                                                      set: { rig.interfaceName = $0 })) {
                    ForEach(rig.interfaces) { Text("\($0.name) · \($0.address)").tag(Optional($0.name)) }
                }
                .fixedSize()
                .help("Red por la que salen los paquetes (la misma que usa STROB3 o los equipos que escuchan)")
                Picker("Pitch", selection: $rig.pitchRange) {
                    ForEach([6.0, 10, 16, 100], id: \.self) { Text($0 == 100 ? "WIDE" : "±\(Int($0))%").tag($0) }
                }
                .fixedSize()
                Picker("Freno", selection: $rig.brakeSeconds) {
                    Text("Freno: instantáneo").tag(0.0)
                    Text("Freno: rápido").tag(0.3)
                    Text("Freno: normal").tag(0.6)
                    Text("Freno: lento").tag(1.5)
                    Text("Freno: muy lento").tag(3.0)
                }
                .fixedSize()
                .help("Cuánto tarda en arrancar y frenar en modo vinilo")
                Button { showMIDI = true } label: { Label("MIDI", systemImage: "pianokeys") }
                    .help("Controlar los decks con un controlador MIDI")
                Toggle(isOn: $showLibrary) { Label("Librería", systemImage: "music.note.list") }
                    .help("Canciones analizadas con rekordbox")
                Toggle(isOn: $rig.sending) { Label("Emitir", systemImage: "dot.radiowaves.left.and.right") }
            }
        }
    }
}

struct DeckView: View {
    @Environment(DeckRig.self) private var rig
    let number: Int
    @State private var dropTargeted = false
    @State private var dropMessage: String?

    var body: some View {
        if let deck = rig.deck(number) {
            let ms = rig.position(number)
            let track = deck.track
            let bpm = track.bpm ?? 0
            let isMaster = rig.sim.masterDeck == number
            VStack(alignment: .leading, spacing: 10) {
                header(deck, isMaster: isMaster)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Menu {
                            Section("Demo (sin audio)") {
                                ForEach(DeckRig.library) { entry in
                                    Button("\(entry.title) · \(Int(entry.bpm)) BPM") { rig.load(number, entry) }
                                }
                            }
                        } label: {
                            Text(track.title).font(.title3.bold()).lineLimit(1)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        if rig.loading.contains(number) { ProgressView().controlSize(.small) }
                        Spacer(minLength: 4)
                        Button { rig.loadNext(number) } label: { Image(systemName: "forward.end.alt.fill") }
                            .buttonStyle(.borderless)
                            .disabled(rig.nextTrack(number) == nil)
                            .help(rig.nextTrack(number).map { "Siguiente de la lista: \($0.title)" } ?? "No hay siguiente canción en la lista")
                        Toggle("AUTO", isOn: Binding(get: { rig.autoNext.contains(number) }, set: { _ in rig.toggleAutoNext(number) }))
                            .toggleStyle(.button)
                            .controlSize(.small)
                            .tint(.green)
                            .help("Al terminar la canción, carga y reproduce la siguiente de la lista")
                    }
                    Text([track.artist, track.key, rig.sources[number] == nil ? "demo sin audio" : nil]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                readout(deck, ms: ms, bpm: bpm)
                if let offset = rig.phaseOffset(number) { PhaseMeter(offset: offset, beatMs: 60_000 / max(bpm * (1 + deck.pitch / 100), 1)) }
                ZoomedWaveform(track: track, positionMs: ms, span: rig.zoomSeconds * 1000, loop: deck.loopStartMs.flatMap { s in deck.loopEndMs.map { (s, $0) } },
                               looping: deck.looping, cuePoint: rig.cuePoints[number])
                    .frame(height: 110)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay { JogArea(number: number, span: rig.zoomSeconds * 1000) }
                    .overlay {
                        // Map mode: the jog has three parts to learn.
                        if rig.midi.mapMode {
                            HStack(spacing: 8) {
                                jogChip("Girar", .jog)
                                jogChip("Girar tocando", .jog2)
                                jogChip("Tocar", .jogTouch)
                            }
                            .padding(10)
                        }
                    }
                OverviewWaveform(number: number, track: track, positionMs: ms)
                    .frame(height: 70)
                transport(deck)
                pitch(deck, bpm: bpm, isMaster: isMaster)
                key(deck, isMaster: isMaster)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(deck.playing ? Color.green.opacity(0.7) : .clear, lineWidth: 1.5))
            .overlay(alignment: .topLeading) {
                if rig.focusedDeck == number {
                    RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor, lineWidth: 2.5).allowsHitTesting(false)
                }
            }
            .simultaneousGesture(TapGesture().onEnded { rig.focusedDeck = number })
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.18))
                        .overlay(Text("Soltar para cargar en el deck \(number)").font(.headline))
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                if let dropMessage {
                    Text(dropMessage).font(.callout.bold()).padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.85)))
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL, .plainText], isTargeted: $dropTargeted) { providers in
                guard let provider = providers.first else { return false }
                Self.droppedFile(provider) { url in
                    DispatchQueue.main.async {
                        let problem = url.map { rig.loadDropped(number, $0) } ?? "Arrastre no reconocido: arrastra una canción de la librería o un archivo de audio"
                        if let problem {
                            dropMessage = problem
                            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { dropMessage = nil }
                        }
                    }
                }
                return true
            }
        }
    }

    /// The file a drop carries: a file URL (Finder) or a path as text (library rows).
    static func droppedFile(_ provider: NSItemProvider, _ done: @escaping @Sendable (URL?) -> Void) {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, error in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL, !url.path.isEmpty {
                    done(url)
                } else if let url = item as? URL, url.isFileURL {
                    done(url)
                } else {
                    loadText(provider, done)
                }
            }
        } else {
            loadText(provider, done)
        }
    }

    private static func loadText(_ provider: NSItemProvider, _ done: @escaping @Sendable (URL?) -> Void) {
        guard provider.canLoadObject(ofClass: NSString.self) else { return done(nil) }
        _ = provider.loadObject(ofClass: NSString.self) { text, error in
            guard let path = (text as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return done(nil) }
            done(path.hasPrefix("file://") ? URL(string: path) : URL(fileURLWithPath: path))
        }
    }

    private func header(_ deck: DJLinkSimulator.Deck, isMaster: Bool) -> some View {
        HStack {
            Text("\(number)").font(.system(size: 30, weight: .heavy, design: .rounded)).monospacedDigit()
            if let data = deck.track.artwork, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 4))
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Deck \(number)").font(.caption.bold())
                Text("rekordbox id \(deck.rekordboxID)").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            if rig.offline.contains(number) {
                Text("DESCONECTADO").font(.caption2.bold()).foregroundStyle(.red)
            }
            Menu {
                Picker("Crossfader", selection: Binding(get: { rig.crossfaderAssign[number] ?? .thru }, set: { rig.setAssign(number, $0) })) {
                    ForEach(DeckRig.CrossfaderSide.allCases, id: \.self) { Text($0.rawValue) }
                }
                Picker("Salida de audio", selection: Binding(get: { rig.outputs[number] }, set: { rig.setOutput(number, $0) })) {
                    Text("Predeterminada del sistema").tag(String?.none)
                    ForEach(AudioOutputs.list()) { Text($0.name).tag(Optional($0.uid)) }
                }
                Divider()
                Toggle("Desconectar de la red", isOn: Binding(get: { rig.offline.contains(number) }, set: { _ in rig.toggleOffline(number) }))
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Crossfader, salida de audio y prueba de desconexión")
            let asking = rig.master.requesting?.deck == number || rig.master.yieldedFrom?.deck == number
            Button(isMaster ? (rig.master.yieldingTo.map { "MASTER → \($0)" } ?? "MASTER") : (asking ? "Master…" : "Master")) {
                rig.setMaster(number)
            }
                .buttonStyle(.bordered)
                .tint(isMaster ? .orange : (asking ? .yellow : nil))
                .controlSize(.small)
                .help("Tempo master de la red")
                .midiMappable(number, .master)
        }
    }

    private func readout(_ deck: DJLinkSimulator.Deck, ms: Double, bpm: Double) -> some View {
        let length = Double(deck.track.durationSeconds * 1000)
        let grid = deck.track.beatGrid
        let index = grid.lastIndex { Double($0.timeMs) <= ms } ?? 0
        let beatInBar = grid.isEmpty ? 1 : grid[index].beatInBar
        let phrase = deck.track.structure?.phrase(at: Int(ms))
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 0) {
                Text(Self.time(ms)).font(.system(.title2, design: .monospaced))
                Text("−" + Self.time(max(length - ms, 0))).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 3) {
                ForEach(1...4, id: \.self) { b in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(b == beatInBar && deck.playing ? (b == 1 ? Color.red : .white) : Color.white.opacity(0.15))
                        .frame(width: 14, height: 8)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 0) {
                Text(String(format: "%.1f", bpm * (1 + deck.pitch / 100))).font(.system(.title2, design: .monospaced))
                Text(phrase?.name ?? "BPM").font(.caption).foregroundStyle(phrase.map { kindColor($0.kind) } ?? .secondary)
            }
        }
    }

    private func transport(_ deck: DJLinkSimulator.Deck) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                PressButton(tint: .orange, active: rig.previewing.contains(number) || (!deck.playing && rig.cuePoints[number] == rig.position(number)),
                            onPress: { rig.cueDown(number) }, onRelease: { rig.cueUp(number) }) {
                    Text("CUE").font(.headline).frame(width: 64, height: 40)
                }
                .help("En pausa: fija el cue y, mientras lo mantienes, suena desde ahí (cue play). Pulsa PLAY sin soltar para seguir. Reproduciendo: vuelve al cue y pausa")
                .midiMappable(number, .cue)
                Button { rig.togglePlay(number) } label: {
                    Image(systemName: deck.playing ? "pause.fill" : "play.fill").font(.headline).frame(width: 64, height: 40)
                }
                .buttonStyle(.borderedProminent)
                .tint(deck.playing ? .green : .gray)
                .help("Play/pausa (espacio)")
                .midiMappable(number, .play)
                Spacer(minLength: 2)
                Button("◀ MEM") { rig.stepMemory(number, -1) }
                    .help("Memoria anterior")
                Button("MEMORY") { rig.storeMemory(number) }
                    .help("Guarda el cue (o el loop activo) como memoria")
                Button("MEM ▶") { rig.stepMemory(number, 1) }
                    .help("Memoria siguiente")
                Spacer(minLength: 2)
                PressButton(tint: .blue, onPress: { rig.nudge(number, -4) }, onRelease: { rig.nudge(number, 0) }) {
                    Image(systemName: "tortoise").frame(width: 26, height: 22)
                }
                .help("Nudge: frena mientras lo mantienes (←)")
                .midiMappable(number, .nudgeBack)
                PressButton(tint: .blue, onPress: { rig.nudge(number, 4) }, onRelease: { rig.nudge(number, 0) }) {
                    Image(systemName: "hare").frame(width: 26, height: 22)
                }
                .help("Nudge: acelera mientras lo mantienes (→)")
                .midiMappable(number, .nudgeForward)
                let jump = rig.jumpBeats[number] ?? 16
                Button { rig.jump(number, beats: -Int(jump)) } label: { Image(systemName: "backward.end.fill") }
                    .help("Beat jump atrás")
                    .midiMappable(number, .jumpBack)
                Menu(jump >= 4 ? "\(Int(jump / 4)) c." : "\(Int(jump)) t.") {
                    ForEach([1.0, 2, 4, 8, 16, 32, 64], id: \.self) { b in
                        Button(b >= 4 ? "\(Int(b / 4)) compás\(b == 4 ? "" : "es")" : "\(Int(b)) tiempo\(b == 1 ? "" : "s")") {
                            rig.setJumpBeats(number, b)
                        }
                    }
                }
                .fixedSize()
                .help("Tamaño del beat jump")
                Button { rig.jump(number, beats: Int(jump)) } label: { Image(systemName: "forward.end.fill") }
                    .help("Beat jump adelante")
                    .midiMappable(number, .jumpForward)
                Toggle(isOn: Binding(get: { deck.reverse }, set: { _ in rig.toggleReverse(number) })) {
                    Text("REV")
                }
                .toggleStyle(.button)
                .tint(.red)
                .help("Reproducir hacia atrás")
                .midiMappable(number, .reverse)
            }
            HStack(spacing: 4) {
                ForEach(1...8, id: \.self) { pad in
                    HotCuePad(number: number, pad: pad)
                        .midiMappable(number, [DeckAction.pad1, .pad2, .pad3, .pad4, .pad5, .pad6, .pad7, .pad8][pad - 1])
                }
            }
            loops(deck)
        }
        .controlSize(.regular)
    }

    private func loops(_ deck: DJLinkSimulator.Deck) -> some View {
        let hasLoop = deck.loopStartMs != nil && deck.loopEndMs != nil
        let beats = deck.track.bpm.flatMap { bpm in
            deck.loopStartMs.flatMap { s in deck.loopEndMs.map { e in (e - s) * bpm / 60_000 } }
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("LOOP").font(.caption.bold()).foregroundStyle(deck.looping ? .orange : .secondary)
                    .frame(width: 44, alignment: .leading)
                Button("IN") { rig.setLoopIn(number) }
                    .tint(rig.loopIn[number] != nil ? .orange : nil)
                    .help("Inicio del loop")
                Button("OUT") { rig.setLoopOut(number) }
                    .disabled(rig.loopIn[number] == nil && !hasLoop)
                    .help("Fin del loop: empieza a repetir")
                Button(deck.looping ? "EXIT" : "RELOOP") { rig.reloopExit(number) }
                    .tint(deck.looping ? .orange : nil)
                    .disabled(!hasLoop)
                    .help(deck.looping ? "Salir del loop" : "Volver a entrar al último loop")
                    .midiMappable(number, .reloopExit)
                Button("½") { rig.resizeLoop(number, 0.5) }.disabled(!hasLoop).help("Loop a la mitad")
                Button("×2") { rig.resizeLoop(number, 2) }.disabled(!hasLoop).help("Loop al doble")
                Spacer(minLength: 0)
                Toggle("SLIP", isOn: Binding(get: { rig.slip.contains(number) }, set: { _ in rig.toggleSlip(number) }))
                    .toggleStyle(.button)
                    .help("Slip: al salir de un loop, sigue donde iría la canción si no hubieras hecho el loop")
                Toggle("QUANTIZE", isOn: Binding(get: { rig.quantize(number) }, set: { _ in rig.toggleQuantize(number) }))
                    .toggleStyle(.button)
                    .help("Cues y loops se ajustan al beat")
            }
            HStack(spacing: 6) {
                Text("BEATS").font(.caption.bold()).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
                ForEach([0.25, 0.5, 1, 2, 4, 8, 16], id: \.self) { b in
                    let label = b < 1 ? "1/\(Int(1 / b))" : "\(Int(b))"
                    let loopButton = Button { rig.beatLoop(number, beats: b) } label: { Text(label).frame(minWidth: 26) }
                        .tint(deck.looping && abs((beats ?? 0) - b) < 0.01 ? .orange : nil)
                        .help("Loop de \(label) tiempo\(b == 1 ? "" : "s")")
                    if b == 4 { loopButton.midiMappable(number, .loop4) } else { loopButton }
                }
            }
            HStack(spacing: 6) {
                Text("ROLL").font(.caption.bold()).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
                ForEach([1.0 / 16, 1.0 / 8, 0.25, 0.5, 1], id: \.self) { b in
                    PressButton(tint: .purple, onPress: { rig.roll(number, beats: b) }, onRelease: { rig.roll(number, beats: nil) }) {
                        Text(b >= 1 ? "1" : "1/\(Int((1 / b).rounded()))").font(.callout).frame(minWidth: 34, minHeight: 22)
                    }
                    .help("Loop roll mientras lo mantienes; al soltar sigue donde iría la canción")
                }
            }
        }
        .buttonStyle(.bordered)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func pitch(_ deck: DJLinkSimulator.Deck, bpm: Double, isMaster: Bool) -> some View {
        HStack(spacing: 8) {
            Text("Pitch").font(.caption)
            Slider(value: Binding(get: { deck.pitch }, set: { rig.setPitch(number, ($0 * 100).rounded() / 100) }),
                   in: -rig.pitchRange...rig.pitchRange)
                .midiMappable(number, .pitch)
            Text(String(format: "%+.2f%%", deck.pitch)).font(.caption.monospaced()).frame(width: 58, alignment: .trailing)
            Button("0") { rig.setPitch(number, 0) }.controlSize(.small).help("Pitch a cero")
            Toggle(rig.bpmOnlySync.contains(number) ? "BPM" : "Sync",
                   isOn: Binding(get: { rig.syncing.contains(number) }, set: { _ in rig.toggleSync(number) }))
                .toggleStyle(.button)
                .controlSize(.small)
                .disabled(isMaster)
                .help("Sigue el tempo y los beats del master (también uno de otro equipo de la red). Si haces nudge queda en BPM sync: solo tempo")
                .midiMappable(number, .sync)
            Toggle("VINYL", isOn: Binding(get: { rig.isVinyl(number) }, set: { _ in rig.toggleVinyl(number) }))
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Modo vinilo: la waveform es el plato (presionar detiene, arrastrar mueve) y play/pausa arrancan y frenan como un tocadiscos")
            Toggle("MT", isOn: Binding(get: { rig.masterTempo.contains(number) }, set: { _ in rig.toggleMasterTempo(number) }))
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Master Tempo: cambia la velocidad sin cambiar el tono")
        }
    }

    /// KEY: the key it sounds in, key shift ±12 and KEY SYNC (CDJ-3000).
    private func key(_ deck: DJLinkSimulator.Deck, isMaster: Bool) -> some View {
        HStack(spacing: 6) {
            Text("KEY").font(.caption.bold()).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
            let key = rig.playingKey(number)
            Text(key.map { $0.offKey ? "\($0.name)?" : "\($0.name) · \($0.camelot)" } ?? "—")
                .font(.callout.monospaced()).frame(minWidth: 78, alignment: .leading)
                .help("Tono que suena ahora (tempo y key shift incluidos). «?» = el pitch lo dejó entre dos tonos")
            Button { rig.setKeyShift(number, deck.keyShift - 1) } label: { Image(systemName: "minus") }
                .disabled(deck.keyShift <= -12)
            Text(deck.keyShift == 0 ? "0" : String(format: "%+d", deck.keyShift)).font(.callout.monospaced()).frame(width: 30)
            Button { rig.setKeyShift(number, deck.keyShift + 1) } label: { Image(systemName: "plus") }
                .disabled(deck.keyShift >= 12)
            Button("RESET") { rig.setKeyShift(number, 0) }.disabled(deck.keyShift == 0)
            Button("KEY SYNC") { rig.keySync(number) }
                .disabled(isMaster || rig.masterKey() == nil || key == nil)
                .help("Cambia el tono para que coincida con el del master (o su relativo mayor/menor)")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func jogChip(_ title: String, _ action: DeckAction) -> some View {
        Text(title).font(.caption.bold()).frame(maxWidth: .infinity, maxHeight: .infinity)
            .midiMappable(number, action)
    }

    static func time(_ ms: Double) -> String {
        let total = Int(ms) / 1000
        return String(format: "%d:%02d.%d", total / 60, total % 60, Int(ms) % 1000 / 100)
    }
}

func kindColor(_ kind: PhraseKind) -> Color {
    let (r, g, b) = kind.rgb
    return Color(red: r, green: g, blue: b)
}

/// The scrolling detail waveform around the playhead (6 seconds), with beat ticks.
struct ZoomedWaveform: View {
    let track: TrackMetadata
    let positionMs: Double
    var span = 6000.0
    var loop: (Double, Double)?
    var looping = false
    var cuePoint: Double?

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            let wave = track.colorWaveform
            let start = positionMs - span / 2
            let perPixel = span / size.width
            let mid = size.height / 2
            for x in stride(from: 0.0, to: size.width, by: 2) {
                let ms = start + x * perPixel
                guard ms >= 0 else { continue }
                let i = Int(ms * 150 / 1000)
                guard i < wave.count else { break }
                let e = wave[i]
                let h = Double((e >> 2) & 0x1F) / 31 * mid
                context.fill(Path(CGRect(x: x, y: mid - h, width: 2, height: h * 2)), with: .color(Overview.color(e)))
            }
            for beat in track.beatGrid where Double(beat.timeMs) >= start && Double(beat.timeMs) <= start + span {
                let x = (Double(beat.timeMs) - start) / perPixel
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: beat.beatInBar == 1 ? 10 : 5)),
                             with: .color(beat.beatInBar == 1 ? .red : .white.opacity(0.7)))
            }
            if let (s, e) = loop, e > start, s < start + span {
                let x0 = max((s - start) / perPixel, 0), x1 = min((e - start) / perPixel, size.width)
                context.fill(Path(CGRect(x: x0, y: 0, width: max(x1 - x0, 1), height: size.height)),
                             with: .color(Color.orange.opacity(looping ? 0.28 : 0.12)))
            }
            for cue in track.cues where Double(cue.positionMs) >= start && Double(cue.positionMs) <= start + span {
                let x = (Double(cue.positionMs) - start) / perPixel
                let color = cue.color.map { Color(red: Double($0[0]) / 255, green: Double($0[1]) / 255, blue: Double($0[2]) / 255) }
                    ?? (cue.hotCue == 0 ? .red : .green)
                context.fill(Path(CGRect(x: x - 1, y: size.height - 12, width: 3, height: 12)), with: .color(color))
            }
            if let cuePoint, cuePoint >= start, cuePoint <= start + span {
                let x = (cuePoint - start) / perPixel
                var tri = Path()
                tri.move(to: CGPoint(x: x - 5, y: 0))
                tri.addLine(to: CGPoint(x: x + 5, y: 0))
                tri.addLine(to: CGPoint(x: x, y: 7))
                context.fill(tri, with: .color(.orange))
            }
            context.fill(Path(CGRect(x: size.width / 2 - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
        }
    }
}

/// Whole-track overview with song structure and cues; click or drag to seek.
struct OverviewWaveform: View {
    @Environment(DeckRig.self) private var rig
    let number: Int
    let track: TrackMetadata
    let positionMs: Double

    var body: some View {
        let overview = rig.overviews[number] ?? Overview()
        let length = max(Double(track.durationSeconds * 1000), 1)
        GeometryReader { geo in
            Canvas { context, size in
                let waveHeight = size.height - 8
                let n = overview.heights.count
                if n > 0 {
                    let w = size.width / Double(n)
                    for i in 0..<n {
                        let h = overview.heights[i] * waveHeight
                        context.fill(Path(CGRect(x: Double(i) * w, y: waveHeight - h, width: max(w, 1), height: h)),
                                     with: .color(overview.colors[i]))
                    }
                }
                for p in track.structure?.phrases ?? [] {
                    let x0 = Double(p.startMs) / length * size.width, x1 = Double(p.endMs) / length * size.width
                    context.fill(Path(CGRect(x: x0, y: size.height - 6, width: max(x1 - x0 - 1, 1), height: 6)),
                                 with: .color(kindColor(p.kind)))
                }
                for cue in track.cues {
                    let x = Double(cue.positionMs) / length * size.width
                    let color = cue.color.map { Color(red: Double($0[0]) / 255, green: Double($0[1]) / 255, blue: Double($0[2]) / 255) }
                    context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: 6)), with: .color(color ?? .orange))
                }
                // Played part dimmed, playhead line.
                let px = positionMs / length * size.width
                context.fill(Path(CGRect(x: 0, y: 0, width: px, height: waveHeight)), with: .color(.black.opacity(0.35)))
                context.fill(Path(CGRect(x: px - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                rig.seek(number, fraction: value.location.x / geo.size.width)
            })
        }
        .help("Clic para saltar (se ajusta al beat)")
    }
}

/// Tracks analysed by rekordbox, from this Mac's rekordbox or a USB export.
struct LibraryView: View {
    @Environment(DeckRig.self) private var rig
    @State private var search = ""
    @State private var selection: AnalyzedTrack.ID?
    /// nil = every track, −1 = history.
    @State private var playlist: Int?
    @State private var sortOrder: [KeyPathComparator<AnalyzedTrack>] = []

    private var results: [AnalyzedTrack] {
        var tracks = rig.library
        if playlist == -1 {
            tracks = rig.history.reversed()
        } else if let playlist, let p = rig.playlists.first(where: { $0.id == playlist }) {
            let byID = Dictionary(rig.library.map { ($0.rekordboxID, $0) }, uniquingKeysWith: { a, _ in a })
            tracks = p.trackIDs.compactMap { byID[$0] }
        }
        if !sortOrder.isEmpty { tracks.sort(using: sortOrder) }
        let words = search.lowercased().split(separator: " ")
        guard !words.isEmpty else { return tracks }
        return tracks.filter { t in
            let text = "\(t.title) \(t.artist) \(t.info?.album ?? "") \(t.info?.genre ?? "") \(t.info?.key ?? "") \(t.audio.path)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    var body: some View {
        let shown = results
        VStack(spacing: 0) {
            HStack {
                Button("rekordbox de este Mac") { rig.scanLibrary(RekordboxLibrary.localAnalysisFolder) }
                    .help(RekordboxLibrary.localAnalysisFolder.path)
                Button("USB o carpeta…") { chooseFolder() }
                    .help("Un USB exportado con rekordbox (con la carpeta PIONEER) o una carpeta USBANLZ")
                if rig.scanning { ProgressView().controlSize(.small) }
                if !rig.playlists.isEmpty {
                    Picker("Playlist", selection: $playlist) {
                        Text("Todas las canciones").tag(Int?.none)
                        Text("Historial (\(rig.history.count))").tag(Optional(-1))
                        ForEach(rig.playlists.filter { !$0.isFolder }) { p in
                            Text("\(p.name) (\(p.trackIDs.count))").tag(Optional(p.id))
                        }
                    }
                    .fixedSize()
                }
                TextField("Buscar", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                Spacer()
                if rig.automix {
                    Button("Parar automix") { rig.stopAutomix() }
                } else {
                    Button { rig.startAutomix(results, from: selection.flatMap { id in results.firstIndex { $0.id == id } } ?? 0) } label: {
                        Label("Automix", systemImage: "shuffle")
                    }
                    .disabled(results.isEmpty || rig.deckNumbers.count < 2)
                    .help("Reproduce la lista en orden (desde la canción seleccionada) mezclando entre dos decks: carga la siguiente, sincroniza y hace el cambio en 32 tiempos, en el outro o antes del final")
                }
                let missing = rig.library.filter { !$0.available }.count
                if missing > 0 {
                    Label("\(missing) sin archivo", systemImage: "questionmark.circle.fill")
                        .font(.caption).foregroundStyle(.orange)
                        .help("Canciones del export.pdb cuyo audio o análisis no está en el disco (se movieron, se borraron o el USB está incompleto)")
                }
                if let folder = rig.libraryFolder {
                    Button { rig.scanLibrary(URL(fileURLWithPath: folder)) } label: { Image(systemName: "arrow.clockwise") }
                        .help("Volver a comprobar los archivos")
                        .disabled(rig.scanning)
                }
                Text("\(results.count) de \(rig.library.count)" + (rig.libraryFromDatabase ? " · export.pdb" : "")).font(.caption).foregroundStyle(.secondary)
            }
            .padding(8)
            if let message = rig.libraryMessage {
                Text(message).font(.caption).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
            }
            if rig.library.isEmpty && !rig.scanning {
                Text("Carga la librería de rekordbox de este Mac o un USB exportado. Solo aparecen canciones ya analizadas (con beat grid, waveform y frases).")
                    .font(.caption).foregroundStyle(.secondary).padding()
                Spacer(minLength: 0)
            } else {
                Table(of: AnalyzedTrack.self, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("Título", value: \.title) { t in
                        HStack(spacing: 4) {
                            if !t.available {
                                Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
                                    .help("No se encuentra el archivo: \(t.audio.path)")
                            }
                            Text(t.title).lineLimit(1).foregroundStyle(t.available ? .primary : .secondary)
                        }
                            .contextMenu {
                                ForEach(rig.deckNumbers, id: \.self) { n in Button("Cargar en el deck \(n)") { rig.load(n, t) } }
                                Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([t.audio]) }
                            }
                    }
                    .width(min: 160, ideal: 260)
                    TableColumn("Artista", value: \.artist) { t in Text(t.artist).lineLimit(1) }
                        .width(min: 100, ideal: 180)
                    TableColumn("BPM", value: \.bpmValue) { t in Text(t.bpmValue > 0 ? String(format: "%.1f", t.bpmValue) : "").monospacedDigit() }
                        .width(54)
                    TableColumn("Key", value: \.keyText) { t in Text(t.keyText).monospaced() }
                        .width(44)
                    TableColumn("Género", value: \.genreText) { t in Text(t.genreText).lineLimit(1).foregroundStyle(.secondary) }
                        .width(min: 60, ideal: 100)
                    TableColumn("Duración", value: \.durationValue) { t in
                        Text(t.durationValue > 0 ? String(format: "%d:%02d", t.durationValue / 60, t.durationValue % 60) : "").monospacedDigit()
                    }
                    .width(60)
                    TableColumn("Cargar") { t in
                        HStack(spacing: 3) {
                            ForEach(rig.deckNumbers, id: \.self) { n in
                                Button("\(n)") { rig.load(n, t) }
                                    .controlSize(.small)
                                    .disabled(!t.available)
                                    .help(t.available ? "Cargar en el deck \(n)" : "Falta el archivo de audio")
                            }
                        }
                    }
                    .width(min: 90, ideal: 120)
                } rows: {
                    ForEach(results) { t in
                        // Drag a row onto a deck to load it.
                        // Drag the path as plain text: it's available at once. (A URL item provider makes
                        // SwiftUI wait on the main thread when the drag starts, which froze the app.)
                        TableRow(t).draggable(t.audio.path)
                    }
                }
            }
        }
        // "Next track" on the decks walks the list shown here.
        .onAppear { rig.browseList = shown }
        .onChange(of: shown.map(\.id)) { rig.browseList = shown }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Elige un USB exportado con rekordbox, su carpeta PIONEER o una carpeta USBANLZ"
        if panel.runModal() == .OK, let url = panel.url { rig.scanLibrary(url) }
    }
}

/// One hot cue pad: press to jump (or store when empty); right-click to rename, recolor or delete.
struct HotCuePad: View {
    @Environment(DeckRig.self) private var rig
    let number: Int
    let pad: Int
    @State private var renaming = false
    @State private var name = ""

    var body: some View {
        let cue = rig.hotCue(number, pad: pad)
        let letter = String(UnicodeScalar(UInt8(64 + pad)))
        let color = cue?.color.map { Color(red: Double($0[0]) / 255, green: Double($0[1]) / 255, blue: Double($0[2]) / 255) }
        Button {
            if NSEvent.modifierFlags.contains(.option), let cue { rig.deleteCue(number, cue) } else { rig.pressPad(number, pad) }
        } label: {
            VStack(spacing: 0) {
                Text(letter).font(.caption.bold())
                if cue?.isLoop == true { Image(systemName: "repeat").font(.system(size: 7)) }
            }
            .frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.borderedProminent)
        .tint(cue == nil ? Color.white.opacity(0.08) : (color ?? .green))
        .help(cue.map { "\($0.label) · \(DeckView.time(Double($0.positionMs))) · ⌥clic borra" } ?? "Vacío: clic guarda un hot cue aquí (o el loop activo)")
        .contextMenu {
            if let cue {
                Button("Renombrar…") {
                    name = cue.name
                    renaming = true
                }
                Menu("Color") {
                    ForEach(Array(DeckRig.padColors.enumerated()), id: \.offset) { i, rgb in
                        Button(["Verde", "Azul", "Rojo", "Naranja", "Morado", "Amarillo", "Cian", "Rosa"][i]) {
                            rig.updateCue(number, cue) { $0.color = rgb }
                        }
                    }
                }
                Button("Borrar", role: .destructive) { rig.deleteCue(number, cue) }
            }
        }
        .alert("Nombre del hot cue \(letter)", isPresented: $renaming) {
            TextField("Nombre", text: $name)
            Button("Guardar") { if let cue { rig.updateCue(number, cue) { $0.name = name } } }
            Button("Cancelar", role: .cancel) {}
        }
    }
}

/// A button that acts on press and on release (CUE, nudge).
struct PressButton<Label: View>: View {
    var tint: Color = .accentColor
    var active = false
    let onPress: () -> Void
    let onRelease: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var pressed = false

    var body: some View {
        label()
            .background(RoundedRectangle(cornerRadius: 6).fill(pressed || active ? tint.opacity(0.85) : Color.white.opacity(0.1)))
            .foregroundStyle(pressed || active ? Color.black : Color.primary)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !pressed else { return }
                    pressed = true
                    onPress()
                }
                .onEnded { _ in
                    pressed = false
                    onRelease()
                })
    }
}

/// How far a deck's beat is from the master's: centred = in phase.
struct PhaseMeter: View {
    let offset: Double
    let beatMs: Double

    var body: some View {
        HStack(spacing: 6) {
            Text("FASE").font(.caption2.bold()).foregroundStyle(.secondary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.1))
                    Rectangle().fill(Color.white.opacity(0.4)).frame(width: 1).offset(x: geo.size.width / 2)
                    Capsule().fill(abs(offset) < 0.03 ? Color.green : .orange)
                        .frame(width: 10)
                        .offset(x: geo.size.width / 2 + offset * geo.size.width - 5)
                }
            }
            .frame(height: 8)
            Text(String(format: "%+.0f ms", offset * beatMs)).font(.caption2.monospaced()).foregroundStyle(.secondary)
                .frame(width: 60, alignment: .trailing)
        }
        .help("Desfase de beat respecto al master (Sync lo alinea)")
    }
}

struct CrossfaderBar: View {
    @Environment(DeckRig.self) private var rig

    var body: some View {
        HStack(spacing: 10) {
            if let status = rig.automixStatus {
                Label(status, systemImage: "shuffle").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Text("Atajos: espacio play · C cue · 1–8 pads · ←→ nudge · ↑↓ pitch · L loop · Tab cambia de deck")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

/// Keyboard control of the focused deck. Typing in a text field is left alone.
@MainActor
final class KeyboardControl {
    static let shared = KeyboardControl()
    private var monitor: Any?
    private var held: Set<UInt16> = []

    func install(_ rig: DeckRig) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self, weak rig] event in
            guard let self, let rig else { return event }
            if NSApp.keyWindow?.firstResponder is NSText { return event }
            if rig.midi.mapMode {
                // Map mode: keys don't play the decks; Esc cancels the learn, or leaves map mode.
                if event.type == .keyDown, event.keyCode == 53 {
                    if rig.midi.learning != nil { rig.midi.learning = nil } else { rig.midi.mapMode = false }
                    return nil
                }
                return event
            }
            if event.modifierFlags.contains(.command) { return event }
            return self.handle(event, rig) ? nil : event
        }
    }

    private func handle(_ e: NSEvent, _ rig: DeckRig) -> Bool {
        let n = rig.focusedDeck
        let down = e.type == .keyDown
        if down, e.isARepeat, [49, 8, 123, 124].contains(e.keyCode) { return true }
        if down { held.insert(e.keyCode) } else { held.remove(e.keyCode) }
        switch e.keyCode {
        case 49: if down { rig.togglePlay(n) }                       // space
        case 8: if down { rig.cueDown(n) } else { rig.cueUp(n) }      // C
        case 123: rig.nudge(n, down ? -4 : 0)                         // ←
        case 124: rig.nudge(n, down ? 4 : 0)                          // →
        case 126, 125:                                                // ↑ ↓
            if down, let d = rig.deck(n) {
                let step = e.modifierFlags.contains(.shift) ? 1.0 : 0.1
                rig.setPitch(n, d.pitch + (e.keyCode == 126 ? step : -step))
            }
        case 37:                                                      // L
            if down, let d = rig.deck(n) { if d.looping { rig.reloopExit(n) } else { rig.beatLoop(n, beats: 4) } }
        case 48:                                                      // Tab
            if down {
                let numbers = rig.deckNumbers
                if let i = numbers.firstIndex(of: n) {
                    rig.focusedDeck = numbers[(i + (e.modifierFlags.contains(.shift) ? numbers.count - 1 : 1)) % numbers.count]
                }
            }
        default:
            guard down, let ch = e.charactersIgnoringModifiers, let digit = Int(ch), (1...8).contains(digit) else { return false }
            rig.pressPad(n, digit)
        }
        return true
    }
}

/// Sort keys for the library table.
extension AnalyzedTrack {
    var bpmValue: Double { info?.bpm ?? 0 }
    var keyText: String { info?.key ?? "" }
    var genreText: String { info?.genre ?? "" }
    var durationValue: Int { info?.durationSeconds ?? 0 }
}

/// Drag on the detail waveform like a jog wheel: while playing it bends the tempo (left = faster,
/// right = slower); while paused it scrubs through the track.
struct JogArea: View {
    @Environment(DeckRig.self) private var rig
    let number: Int
    let span: Double
    @State private var scrubStart: Double?

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: rig.isVinyl(number) ? 0 : 2)
                    .onChanged { value in
                        guard let deck = rig.deck(number) else { return }
                        let dx = value.translation.width
                        if rig.isVinyl(number) {
                            // Vinyl: the hand stops the record and moves it.
                            let start = scrubStart ?? rig.position(number)
                            if scrubStart == nil { rig.touchJog(number) }
                            scrubStart = start
                            rig.scrub(number, toMs: start - dx * span / geo.size.width)
                        } else if deck.playing && scrubStart == nil {
                            rig.nudge(number, min(max(-dx / geo.size.width * 24, -16), 16))
                        } else {
                            let start = scrubStart ?? rig.position(number)
                            scrubStart = start
                            rig.scrub(number, toMs: start - dx * span / geo.size.width)
                        }
                    }
                    .onEnded { _ in
                        if rig.isVinyl(number) {
                            rig.releaseJog(number)
                        } else if scrubStart == nil {
                            rig.nudge(number, 0)
                        } else {
                            rig.endScrub(number)
                        }
                        scrubStart = nil
                    })
        }
        .help("VINYL: presiona para detener el disco y arrastra para moverlo. CDJ: arrastrar acelera (izquierda) o frena (derecha); en pausa busca")
    }
}

/// A DJM-style mixer: per channel trim, 3-band EQ, colour filter, fader and meter; crossfader and master.
struct MixerView: View {
    @Environment(DeckRig.self) private var rig

    static func width(for decks: Int) -> CGFloat { CGFloat(decks) * 74 + 70 }

    var body: some View {
        @Bindable var rig = rig
        VStack(spacing: 10) {
            HStack {
                Text("DJM").font(.headline)
                Spacer()
                Toggle("En la red", isOn: $rig.mixerOnNetwork)
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help("Anuncia este mixer en Pro DJ Link (dispositivo 33) con qué canales están al aire")
            }
            HStack(alignment: .top, spacing: 6) {
                ForEach(rig.deckNumbers, id: \.self) { n in ChannelStrip(number: n) }
                VStack(spacing: 8) {
                    Text("MASTER").font(.caption2.bold()).foregroundStyle(.secondary)
                    Knob(value: Binding(get: { rig.masterLevel }, set: { rig.setMasterLevel($0) }), range: 0...1, center: nil,
                         label: "\(Int(rig.masterLevel * 100))")
                        .midiMappable(0, .masterLevel)
                    Spacer()
                }
                .frame(width: 56)
            }
            VStack(spacing: 2) {
                Slider(value: Binding(get: { rig.crossfader }, set: { rig.setCrossfader($0) }), in: -1...1)
                    .midiMappable(0, .crossfader)
                HStack {
                    Text("A").font(.caption.bold())
                    Spacer()
                    Button("CROSSFADER") { rig.setCrossfader(0) }
                        .buttonStyle(.plain).font(.caption2.bold()).foregroundStyle(.secondary)
                        .help("Clic para centrar")
                    Spacer()
                    Text("B").font(.caption.bold())
                }
            }
        }
        .padding(10)
        .frame(width: Self.width(for: rig.deckNumbers.count))
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
    }
}

struct ChannelStrip: View {
    @Environment(DeckRig.self) private var rig
    let number: Int

    var body: some View {
        let c = rig.channel(number)
        let onAir = rig.outputLevel(number) > 0.02
        VStack(spacing: 6) {
            Text("CH \(number)").font(.caption.bold()).foregroundStyle(onAir ? .red : .secondary)
            knob("TRIM", \.trim, -24...9, center: 0, unit: "dB").midiMappable(number, .trim)
            knob("HI", \.high, -26...6, center: 0, unit: "dB").midiMappable(number, .eqHigh)
            knob("MID", \.mid, -26...6, center: 0, unit: "dB").midiMappable(number, .eqMid)
            knob("LOW", \.low, -26...6, center: 0, unit: "dB").midiMappable(number, .eqLow)
            VStack(spacing: 1) {
                Text("COLOR").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                Knob(value: Binding(get: { c.filter }, set: { v in rig.setChannel(number) { $0.filter = v } }),
                     range: -1...1, center: 0, label: c.filter < -0.02 ? "LPF" : (c.filter > 0.02 ? "HPF" : "—"), tint: .cyan)
                    .midiMappable(number, .filter)
            }
            HStack(alignment: .bottom, spacing: 4) {
                LevelMeter(level: rig.meterLevel(number))
                VerticalSlider(value: Binding(get: { rig.volumes[number] ?? 0 }, set: { rig.setVolume(number, $0) }))
                    .midiMappable(number, .volume)
            }
            .frame(height: 150)
            Picker("", selection: Binding(get: { rig.crossfaderAssign[number] ?? .thru }, set: { rig.setAssign(number, $0) })) {
                ForEach(DeckRig.CrossfaderSide.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .controlSize(.mini)
            .frame(width: 66)
            .help("Lado del crossfader")
        }
        .frame(width: 68)
    }

    private func knob(_ title: String, _ key: WritableKeyPath<DeckRig.Channel, Double>, _ range: ClosedRange<Double>,
                      center: Double, unit: String) -> some View {
        let value = rig.channel(number)[keyPath: key]
        return VStack(spacing: 1) {
            Text(title).font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
            Knob(value: Binding(get: { value }, set: { v in rig.setChannel(number) { $0[keyPath: key] = v } }),
                 range: range, center: center,
                 label: value <= range.lowerBound + 0.5 && title != "TRIM" ? "KILL" : String(format: "%+.0f", value),
                 tint: value <= range.lowerBound + 0.5 && title != "TRIM" ? .red : .orange)
        }
    }
}

/// A rotary knob: drag up/down to turn, double-click to reset to the centre.
struct Knob: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let center: Double?
    var label = ""
    var tint: Color = .orange
    @State private var start: Double?

    var body: some View {
        let span = range.upperBound - range.lowerBound
        let fraction = (value - range.lowerBound) / span
        let angle = Angle.degrees(-135 + 270 * fraction)
        VStack(spacing: 0) {
            ZStack {
                Circle().fill(Color.white.opacity(0.12))
                Circle().trim(from: 0, to: 0.75 * fraction)
                    .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Rectangle().fill(Color.white).frame(width: 2, height: 9).offset(y: -7).rotationEffect(angle)
            }
            .frame(width: 30, height: 30)
            Text(label).font(.system(size: 8).monospacedDigit()).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                let base = start ?? value
                start = base
                value = min(max(base - g.translation.height / 120 * span, range.lowerBound), range.upperBound)
            }
            .onEnded { _ in start = nil })
        .onTapGesture(count: 2) { value = center ?? range.upperBound }
        .help("Arrastra arriba/abajo; doble clic lo centra")
    }
}

struct VerticalSlider: View {
    @Binding var value: Double

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.black.opacity(0.5)).frame(width: 6)
                RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.85))
                    .frame(width: 28, height: 14)
                    .offset(y: -CGFloat(value) * (h - 14))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                value = min(max(1 - (g.location.y - 7) / (h - 14), 0), 1)
            })
        }
        .frame(width: 30)
        .help("Fader de canal: arriba = al aire")
    }
}

struct LevelMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { geo in
            let segments = 15
            VStack(spacing: 2) {
                ForEach((0..<segments).reversed(), id: \.self) { i in
                    let threshold = Float(i + 1) / Float(segments)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(level >= threshold * 0.95 ? (i >= 13 ? Color.red : i >= 10 ? .orange : .green) : Color.white.opacity(0.08))
                }
            }
            .frame(width: 8, height: geo.size.height)
        }
        .frame(width: 8)
    }
}

