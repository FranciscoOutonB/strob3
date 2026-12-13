import AppKit
import FotonCore
import SwiftUI

@main
struct VirtualCDJApp: App {
    @State private var rig = CDJRig()

    var body: some Scene {
        WindowGroup("Virtual CDJ") {
            RigView()
                .environment(rig)
                .frame(minWidth: 760, minHeight: 560)
                .preferredColorScheme(.dark)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandMenu("Decks") {
                ForEach(1...4, id: \.self) { n in
                    Button("Play/Pausa deck \(n)") { rig.togglePlay(n) }
                        .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: [])
                }
            }
        }
    }
}

struct RigView: View {
    @Environment(CDJRig.self) private var rig
    @AppStorage("showLibrary") private var showLibrary = true

    var body: some View {
        @Bindable var rig = rig
        VStack(spacing: 0) {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(rig.decks, id: \.number) { deck in
                        DeckView(number: deck.number)
                            .frame(width: 360)
                    }
                }
                .padding(12)
            }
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
                    Text("Emitiendo Pro DJ Link como \(rig.decks.count) × CDJ-3000").foregroundStyle(.secondary)
                } else {
                    Text("Sin emitir").foregroundStyle(.secondary)
                }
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
                .help("Red por la que salen los paquetes (la misma que usa Foton o los equipos que escuchan)")
                Picker("Pitch", selection: $rig.pitchRange) {
                    ForEach([6.0, 10, 16, 100], id: \.self) { Text($0 == 100 ? "WIDE" : "±\(Int($0))%").tag($0) }
                }
                .fixedSize()
                Toggle(isOn: $showLibrary) { Label("Librería", systemImage: "music.note.list") }
                    .help("Canciones analizadas con rekordbox")
                Toggle(isOn: $rig.sending) { Label("Emitir", systemImage: "dot.radiowaves.left.and.right") }
            }
        }
    }
}

struct DeckView: View {
    @Environment(CDJRig.self) private var rig
    let number: Int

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
                                ForEach(CDJRig.library) { entry in
                                    Button("\(entry.title) · \(Int(entry.bpm)) BPM") { rig.load(number, entry) }
                                }
                            }
                        } label: {
                            Text(track.title).font(.title3.bold()).lineLimit(1)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        if rig.loading.contains(number) { ProgressView().controlSize(.small) }
                    }
                    Text([track.artist, track.key, rig.sources[number] == nil ? "demo sin audio" : nil]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                readout(deck, ms: ms, bpm: bpm)
                ZoomedWaveform(track: track, positionMs: ms)
                    .frame(height: 70)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                OverviewWaveform(number: number, track: track, positionMs: ms)
                    .frame(height: 54)
                transport(deck)
                pitch(deck, bpm: bpm, isMaster: isMaster)
                channel()
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(deck.playing ? Color.green.opacity(0.7) : .clear, lineWidth: 1.5))
        }
    }

    private func header(_ deck: DJLinkSimulator.Deck, isMaster: Bool) -> some View {
        HStack {
            Text("\(number)").font(.system(size: 30, weight: .heavy, design: .rounded)).monospacedDigit()
            VStack(alignment: .leading, spacing: 0) {
                Text("CDJ-3000").font(.caption.bold())
                Text("rekordbox id \(deck.rekordboxID)").font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Button(isMaster ? "MASTER" : "Master") { rig.setMaster(number) }
                .buttonStyle(.bordered)
                .tint(isMaster ? .orange : nil)
                .controlSize(.small)
                .help("Tempo master de la red")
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
        HStack(spacing: 8) {
            Button { rig.cue(number) } label: { Text("CUE").frame(width: 44, height: 30) }
                .buttonStyle(.bordered)
                .tint(.orange)
            Button { rig.togglePlay(number) } label: {
                Image(systemName: deck.playing ? "pause.fill" : "play.fill").frame(width: 44, height: 30)
            }
            .buttonStyle(.borderedProminent)
            .tint(deck.playing ? .green : .gray)
            .help("También con la tecla \(number)")
            Spacer(minLength: 4)
            ForEach(deck.track.cues.filter { $0.hotCue > 0 }, id: \.hotCue) { cue in
                Button { rig.hotCue(number, cue) } label: { Text(cue.label.prefix(1)).frame(width: 18) }
                    .buttonStyle(.bordered)
                    .tint(cue.color.map { Color(red: Double($0[0]) / 255, green: Double($0[1]) / 255, blue: Double($0[2]) / 255) })
                    .help(cue.label)
            }
            Spacer(minLength: 4)
            Button { rig.jump(number, beats: -16) } label: { Image(systemName: "backward.end") }
                .help("Saltar 4 compases atrás")
            Button { rig.jump(number, beats: 16) } label: { Image(systemName: "forward.end") }
                .help("Saltar 4 compases adelante")
        }
        .controlSize(.small)
    }

    private func pitch(_ deck: DJLinkSimulator.Deck, bpm: Double, isMaster: Bool) -> some View {
        HStack(spacing: 8) {
            Text("Pitch").font(.caption)
            Slider(value: Binding(get: { deck.pitch }, set: { rig.setPitch(number, ($0 * 100).rounded() / 100) }),
                   in: -rig.pitchRange...rig.pitchRange)
            Text(String(format: "%+.2f%%", deck.pitch)).font(.caption.monospaced()).frame(width: 58, alignment: .trailing)
            Button("0") { rig.setPitch(number, 0) }.controlSize(.small).help("Pitch a cero")
            Toggle("Sync", isOn: Binding(get: { rig.syncing.contains(number) }, set: { _ in rig.toggleSync(number) }))
                .toggleStyle(.button)
                .controlSize(.small)
                .disabled(isMaster)
                .help("Iguala el tempo del master")
            Toggle("MT", isOn: Binding(get: { rig.masterTempo.contains(number) }, set: { _ in rig.toggleMasterTempo(number) }))
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Master Tempo: cambia la velocidad sin cambiar el tono")
        }
    }

    private func channel() -> some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.wave.2").font(.caption)
            Slider(value: Binding(get: { rig.volumes[number] ?? 0 }, set: { rig.setVolume(number, $0) }), in: 0...1)
            Text((rig.volumes[number] ?? 0) > 0.02 ? "ON AIR" : "off")
                .font(.caption2.bold())
                .foregroundStyle((rig.volumes[number] ?? 0) > 0.02 ? Color.red : .secondary)
                .frame(width: 44)
        }
        .help("Fader de canal: volumen del deck. Arriba = on air para la red")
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

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            let wave = track.colorWaveform
            let span = 6000.0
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
            context.fill(Path(CGRect(x: size.width / 2 - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
        }
    }
}

/// Whole-track overview with song structure and cues; click or drag to seek.
struct OverviewWaveform: View {
    @Environment(CDJRig.self) private var rig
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
    @Environment(CDJRig.self) private var rig
    @State private var search = ""
    @State private var selection: AnalyzedTrack.ID?

    private var results: [AnalyzedTrack] {
        let words = search.lowercased().split(separator: " ")
        guard !words.isEmpty else { return rig.library }
        return rig.library.filter { t in
            let text = t.audio.path.lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("rekordbox de este Mac") { rig.scanLibrary(RekordboxLibrary.localAnalysisFolder) }
                    .help(RekordboxLibrary.localAnalysisFolder.path)
                Button("USB o carpeta…") { chooseFolder() }
                    .help("Un USB exportado con rekordbox (con la carpeta PIONEER) o una carpeta USBANLZ")
                if rig.scanning { ProgressView().controlSize(.small) }
                TextField("Buscar", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                Spacer()
                Text("\(rig.library.count) canciones").font(.caption).foregroundStyle(.secondary)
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
                List(results, selection: $selection) { track in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.audio.deletingPathExtension().lastPathComponent).lineLimit(1)
                            Text(track.audio.deletingLastPathComponent().path).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if track.ext == nil { Text("sin EXT").font(.caption2).foregroundStyle(.orange).help("Sin waveform a color ni frases") }
                        ForEach(rig.decks, id: \.number) { d in
                            Button("\(d.number)") { rig.load(d.number, track) }
                                .controlSize(.small)
                                .help("Cargar en el deck \(d.number)")
                        }
                    }
                    .contextMenu {
                        ForEach(rig.decks, id: \.number) { d in Button("Cargar en el deck \(d.number)") { rig.load(d.number, track) } }
                        Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([track.audio]) }
                    }
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Elige un USB exportado con rekordbox, su carpeta PIONEER o una carpeta USBANLZ"
        if panel.runModal() == .OK, let url = panel.url { rig.scanLibrary(url) }
    }
}
