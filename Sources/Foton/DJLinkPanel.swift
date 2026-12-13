import FotonCore
import SwiftUI

/// Bottom drawer tab: Pro DJ Link players and the time engine (timecode, showlist, triggers).
struct DJLinkPanel: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        let dj = controller.djlink
        HStack(alignment: .top, spacing: 0) {
            DJLinkSettings()
                .frame(width: 190)
                .padding(10)
            Divider()
            if dj.enabled {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        if dj.loadedPlayers.isEmpty {
                            Text("Esperando players… (CDJs en la misma red, con Link activado)")
                                .font(.callout).foregroundStyle(.secondary).padding()
                        }
                        ForEach(dj.loadedPlayers, id: \.number) { PlayerCard(player: $0) }
                    }
                    .padding(8)
                }
                .frame(maxWidth: .infinity)
                Divider()
                TimeEnginePanel()
                    .frame(width: 430)
            } else {
                ContentUnavailableView("Pro DJ Link apagado", systemImage: "opticaldiscdrive",
                                       description: Text("Actívalo para seguir los CDJs, o usa el simulador para preparar el show sin equipos."))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(minHeight: 150, idealHeight: InspectorView.height + 70, maxHeight: .infinity)
        .background(.background)
    }
}

private struct DJLinkSettings: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        @Bindable var dj = controller.djlink
        VStack(alignment: .leading, spacing: 8) {
            Text("Pro DJ Link").font(.headline)
            Toggle("Activado", isOn: $dj.enabled)
            Toggle("Simulador (sin CDJs)", isOn: $dj.simulate)
                .help("Dos decks virtuales con beat grid, cues y waveform, para armar triggers sin equipos")
            Picker("Red", selection: $dj.interface) {
                Text(dj.detectedInterface.map { "Automática (\($0))" } ?? "Automática").tag(String?.none)
                ForEach(NetworkInterface.list()) { Text("\($0.name) · \($0.address)").tag(Optional($0.name)) }
            }
            .disabled(dj.simulate)
            Toggle("Hacerse pasar por un player", isOn: $dj.posesAsPlayer)
                .help("Con 4 players en la red, pide la metadata con el número de otro player real. Sirve con equipos viejos sin USB legible por red, pero puede confundirlos en vivo. Apagado: lee el USB directo.")
            if let message = dj.message {
                Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(4)
            }
            Spacer(minLength: 0)
            Text(ProDJLinkNotice.short).font(.caption2).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One CDJ: number, state badges, tempo, beat in bar, track, waveform with cues and playhead.
private struct PlayerCard: View {
    @Environment(ShowController.self) private var controller
    let player: DJPlayer

    var body: some View {
        let dj = controller.djlink
        let meta = player.metadata
        let source = controller.show.showlist.source
        let pinned = source == .player(player.number)
        let followed = controller.timeSourcePlayer?.number == player.number
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("\(player.number)").font(.title2.bold().monospacedDigit())
                VStack(alignment: .leading, spacing: 0) {
                    Text(player.name.isEmpty ? "Player" : player.name).font(.caption.bold())
                    Text(player.ip).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if followed { badge(pinned ? "SIGUIENDO" : "SIGUIENDO · MASTER", true, .blue) }
                badge("MASTER", player.isMaster, .orange)
                badge("ON AIR", player.isOnAir, .red)
                badge(player.isPlaying ? "▶" : "❚❚", true, player.isPlaying ? .green : .gray)
            }
            HStack(spacing: 8) {
                if let data = meta?.artwork, let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 3))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(meta?.title ?? (player.trackKey == nil ? "Sin track" : "Cargando metadata…"))
                        .font(.callout.bold()).lineLimit(1)
                    Text([meta?.artist, meta?.key].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            PlayerLive(number: player.number)
            if controller.djlink.simulate {
                HStack {
                    Button(player.isPlaying ? "Pausa" : "Play") { dj.simulatorPlay(player.number, !player.isPlaying) }
                    Button("Master") { dj.simulatorMaster(player.number) }.disabled(player.isMaster)
                    Button("Al drop") {
                        if let drop = meta?.cues.first(where: { $0.hotCue == 2 }) {
                            dj.simulatorSeek(player.number, toMs: max(drop.positionMs - 8000, 0))
                        }
                    }
                    .help("Salta a 8 s antes del hot cue B")
                }
                .controlSize(.small)
            }
        }
        .padding(8)
        .frame(width: 330)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(player.isOnAir ? 0.9 : 0.4)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(player.isMaster ? Color.orange : .clear, lineWidth: 1.5))
        .overlay(RoundedRectangle(cornerRadius: 8).inset(by: -3).stroke(followed ? Color.blue : .clear, lineWidth: pinned ? 3 : 1.5))
        .contentShape(Rectangle())
        .onTapGesture {
            // Tap to follow this player; tap the followed one again to go back to the tempo master.
            controller.show.showlist.source = pinned ? .master : .player(player.number)
        }
        .help(pinned ? "Siguiendo este player · toca para volver a seguir al master"
                     : "Toca para que el tiempo, los triggers y el audio reactivo sigan a este player")
    }

    private func badge(_ text: String, _ on: Bool, _ color: Color) -> some View {
        Text(text).font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 3).fill(on ? color : Color.secondary.opacity(0.15)))
            .foregroundStyle(on ? .white : .secondary)
    }
}

private struct BeatDots: View {
    let beatInBar: Int

    var body: some View {
        HStack(spacing: 3) {
            ForEach(1...4, id: \.self) { n in
                Circle().fill(n == beatInBar ? (n == 1 ? Color.red : .orange) : Color.secondary.opacity(0.25))
                    .frame(width: 7, height: 7)
            }
        }
    }
}

private func formatTime(_ ms: Int) -> String {
    let s = max(ms, 0) / 1000
    return String(format: "%d:%02d.%d", s / 60, s % 60, max(ms, 0) % 1000 / 100)
}

private func cueColor(_ cue: DJCue) -> Color {
    if let c = cue.color { return Color(red: Double(c[0]) / 255, green: Double(c[1]) / 255, blue: Double(c[2]) / 255) }
    return cue.hotCue > 0 ? .green : .red
}

/// Whole-track overview with cue markers and playhead.
private struct WaveformPreviewView: View {
    let metadata: TrackMetadata?
    let positionMs: Int?

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.35)))
            guard let m = metadata, !m.waveformPreview.isEmpty else { return }
            let columns = m.waveformPreview
            let w = size.width / CGFloat(columns.count)
            var path = Path()
            for (i, h) in columns.enumerated() {
                let height = CGFloat(h) / 31 * size.height
                path.addRect(CGRect(x: CGFloat(i) * w, y: size.height - height, width: max(w, 1), height: height))
            }
            ctx.fill(path, with: .color(Color(red: 0.35, green: 0.6, blue: 1)))
            let duration = Double(max(m.durationSeconds, 1) * 1000)
            for cue in m.cues {
                let x = CGFloat(Double(cue.positionMs) / duration) * size.width
                ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(cueColor(cue)))
            }
            if let p = positionMs {
                let x = CGFloat(Double(p) / duration) * size.width
                ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

/// Scrolling close-up around the playhead (±4 s), 150 segments per second.
private struct WaveformDetailView: View {
    let player: DJPlayer
    let positionMs: Int?
    static let windowMs = 8000.0

    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.5)))
            guard let m = player.metadata, let position = positionMs, !m.waveformDetail.isEmpty || !m.colorWaveform.isEmpty else { return }
            let useColor = !m.colorWaveform.isEmpty
            let count = useColor ? m.colorWaveform.count : m.waveformDetail.count
            let start = Double(position) - Self.windowMs / 2
            let pxPerMs = size.width / Self.windowMs
            let mid = size.height / 2
            let step = max(1, Int((Self.windowMs * 0.15) / Double(size.width)))
            var segment = max(0, Int(start * 0.15))
            let last = min(count - 1, Int((start + Self.windowMs) * 0.15))
            while segment <= last {
                let x = (Double(segment) / 0.15 - start) * pxPerMs
                let h: CGFloat
                let color: Color
                if useColor {
                    let v = m.colorWaveform[segment]
                    h = CGFloat((v >> 2) & 0x1F) / 31 * mid
                    color = Color(red: Double(v >> 13 & 7) / 7, green: Double(v >> 10 & 7) / 7, blue: Double(v >> 7 & 7) / 7)
                } else {
                    let byte = m.waveformDetail[segment]
                    h = CGFloat(byte & 0x1F) / 31 * mid
                    let white = Double(byte >> 5) / 7
                    color = Color(red: 0.3 + 0.7 * white, green: 0.55 + 0.45 * white, blue: 1)
                }
                ctx.fill(Path(CGRect(x: x, y: mid - h, width: max(CGFloat(step) / 0.15 * pxPerMs, 1), height: h * 2)),
                         with: .color(color))
                segment += step
            }
            // Block starts.
            for phrase in m.structure?.phrases ?? [] where Double(phrase.startMs) >= start && Double(phrase.startMs) <= start + Self.windowMs {
                let x = (Double(phrase.startMs) - start) * pxPerMs
                let (r, g, b) = phrase.kind.rgb
                ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(Color(red: r, green: g, blue: b)))
            }
            // Beat lines (downbeats brighter) from the grid.
            for beat in m.beatGrid where Double(beat.timeMs) >= start && Double(beat.timeMs) <= start + Self.windowMs {
                let x = (Double(beat.timeMs) - start) * pxPerMs
                ctx.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                         with: .color(.white.opacity(beat.beatInBar == 1 ? 0.6 : 0.15)))
            }
            for cue in m.cues where Double(cue.positionMs) >= start && Double(cue.positionMs) <= start + Self.windowMs {
                let x = (Double(cue.positionMs) - start) * pxPerMs
                ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 3, height: size.height)), with: .color(cueColor(cue)))
            }
            ctx.fill(Path(CGRect(x: size.width / 2 - 1, y: 0, width: 2, height: size.height)), with: .color(.red))
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

/// Timecode readout, source and rate, and the showlist entry of the playing track with its triggers.
private struct TimeEnginePanel: View {
    @Environment(ShowController.self) private var controller
    @AppStorage("djlinkTab") private var tab = 0

    var body: some View {
        let showlist = controller.show.showlist
        let track = controller.currentShowTrack
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                TimecodeReadout()
                Spacer()
                Picker("", selection: Binding(get: { showlist.rate }, set: { r in controller.show.showlist.rate = r })) {
                    ForEach(TimecodeRate.allCases, id: \.self) { Text($0.rawValue + " fps").tag($0) }
                }
                .labelsHidden()
                // Fixed width: `.fixedSize()` collapsed these menus to one character on macOS 26.
                .frame(width: 110)
            }
            HStack {
                Picker("Fuente", selection: Binding(get: { showlist.source }, set: { s in controller.show.showlist.source = s })) {
                    Text("Master").tag(TimeSource.master)
                    ForEach(1...6, id: \.self) { Text("Player \($0)").tag(TimeSource.player($0)) }
                }
                .frame(width: 160)
                Toggle("Seguir BPM", isOn: Binding(get: { showlist.followMasterBPM }, set: { v in controller.show.showlist.followMasterBPM = v }))
                    .help("El tempo del show y los phasers en BPM siguen al player master, alineados al compás")
                Toggle("Triggers", isOn: Binding(get: { showlist.triggersEnabled }, set: { v in controller.show.showlist.triggersEnabled = v }))
            }
            .controlSize(.small)
            Text(controller.timeSourceDescription).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if let last = controller.lastTrigger {
                Text("Último: \(last)").font(.caption).foregroundStyle(.orange).lineLimit(1)
            }
            Picker("", selection: $tab) {
                Text("Triggers").tag(0)
                Text("Bloques").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if tab == 1 {
                BlocksEditor()
            } else {
            if let track {
                HStack {
                    Text(track.title).font(.callout.bold()).lineLimit(1)
                    Spacer()
                    Text("Offset").foregroundStyle(.secondary)
                    TextField("", text: Binding(
                        get: { showlist.rate.format(track.offsetMs) },
                        set: { text in if let ms = parseTimecode(text, rate: showlist.rate) { controller.updateShowTrack(track.id) { $0.offsetMs = ms } } }))
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                        .frame(width: 100)
                        .help("Timecode al inicio del track (HH:MM:SS:FF)")
                }
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(track.triggers) { trigger in TriggerRow(track: track, trigger: trigger) }
                    }
                }
            } else {
                Text("El track que suena no está en la showlist.").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            HStack {
                Button(track == nil ? "Añadir track" : "Trigger aquí") {
                    if track == nil { controller.addCurrentTrackToShowlist() } else { controller.addTriggerHere() }
                }
                .disabled(controller.timeSourcePlayer == nil)
                Button("Triggers desde cues") { controller.addTriggersFromCues() }
                    .disabled(controller.timeSourcePlayer?.metadata?.cues.isEmpty ?? true)
                Spacer()
                Text("\(showlist.tracks.count) tracks").font(.caption).foregroundStyle(.secondary)
                if let track {
                    Button(role: .destructive) { controller.deleteShowTrack(track.id) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Quitar este track de la showlist")
                }
            }
            .controlSize(.small)
            }
        }
        .padding(10)
    }
}

/// Colored song blocks across the track, the current one outlined.
private struct StructureBar: View {
    let structure: SongStructure
    let durationMs: Int
    let positionMs: Int?

    var body: some View {
        Canvas { ctx, size in
            let total = Double(max(durationMs, structure.phrases.last?.endMs ?? 1, 1))
            for phrase in structure.phrases {
                let x0 = CGFloat(Double(phrase.startMs) / total) * size.width
                let x1 = CGFloat(Double(phrase.endMs) / total) * size.width
                let rect = CGRect(x: x0, y: 0, width: max(x1 - x0 - 1, 1), height: size.height)
                let (r, g, b) = phrase.kind.rgb
                let current = positionMs.map { $0 >= phrase.startMs && $0 < phrase.endMs } ?? false
                ctx.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(Color(red: r, green: g, blue: b).opacity(current ? 1 : 0.55)))
                if current { ctx.stroke(Path(roundedRect: rect, cornerRadius: 2), with: .color(.white), lineWidth: 1.5) }
                if rect.width > 34 {
                    ctx.draw(Text(phrase.name).font(.system(size: 9, weight: .semibold)).foregroundStyle(.black.opacity(0.8)),
                             at: CGPoint(x: rect.midX, y: rect.midY))
                }
            }
        }
        .help(structure.phrases.map { "\($0.name) (\($0.bars) compases)" }.joined(separator: " · "))
    }
}

/// Global rules per block kind, and per-block assignments for the playing track.
private struct BlocksEditor: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        let showlist = controller.show.showlist
        let player = controller.timeSourcePlayer
        let structure = player?.metadata?.structure
        let track = controller.currentShowTrack
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle("Bloques activos", isOn: Binding(get: { showlist.blocksEnabled },
                                                        set: { v in controller.show.showlist.blocksEnabled = v }))
                Spacer()
                if let block = controller.currentBlock {
                    Text("Ahora: \(block.name)").font(.caption.bold()).foregroundStyle(color(block.kind))
                }
            }
            .controlSize(.small)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Para todos los temas").font(.caption.bold()).foregroundStyle(.secondary)
                    ForEach(PhraseKind.allCases, id: \.self) { kind in
                        let rule = showlist.rule(for: kind)
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(color(kind)).frame(width: 10, height: 14)
                            Text(kind.label).font(.caption).frame(width: 92, alignment: .leading)
                            TextField(kind == .fill ? "al empezar el fill…" : "comando al entrar…", text: Binding(
                                get: { rule.command }, set: { v in controller.setPhraseRule(kind) { $0.command = v } }))
                                .font(.caption.monospaced())
                            CueAssignMenu { command in controller.setPhraseRule(kind) { $0.command = command } }
                            Toggle("", isOn: Binding(get: { rule.enabled }, set: { v in controller.setPhraseRule(kind) { $0.enabled = v } }))
                                .labelsHidden()
                        }
                    }
                    Divider().padding(.vertical, 2)
                    if let structure, let player {
                        Text("Este track: \(player.metadata?.title ?? "") (manda sobre la regla)")
                            .font(.caption.bold()).foregroundStyle(.secondary).lineLimit(1)
                        ForEach(structure.phrases, id: \.index) { phrase in
                            let current = controller.currentBlock?.index == phrase.index
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 2).fill(color(phrase.kind)).frame(width: 10, height: 14)
                                Text("\(phrase.index). \(phrase.name)").font(.caption.weight(current ? .bold : .regular))
                                    .frame(width: 72, alignment: .leading)
                                Text(clock(phrase.startMs) + " · \(phrase.bars)c").font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary).frame(width: 58, alignment: .leading)
                                TextField(showlist.rule(for: phrase.kind).command.isEmpty ? "sin asignar" : showlist.rule(for: phrase.kind).command,
                                          text: Binding(get: { track?.blockAssignments[phrase.index] ?? "" },
                                                        set: { v in controller.assignBlock(phrase.index, command: v) }))
                                    .font(.caption.monospaced())
                                CueAssignMenu { command in controller.assignBlock(phrase.index, command: command) }
                            }
                            .padding(.vertical, 1)
                            .background(current ? Color.accentColor.opacity(0.15) : .clear)
                        }
                    } else {
                        Text(player == nil ? "Sin player de referencia." : "Este track no trae análisis de frases (actívalo en rekordbox: Phrase).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
            }
        }
    }

    private func color(_ kind: PhraseKind) -> Color {
        let (r, g, b) = kind.rgb
        return Color(red: r, green: g, blue: b)
    }

    private func clock(_ ms: Int) -> String {
        let s = max(ms, 0) / 1000
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Menu of Foton cues; picking one gives its "goto cue" command.
private struct CueAssignMenu: View {
    @Environment(ShowController.self) private var controller
    let onPick: (String) -> Void

    var body: some View {
        Menu {
            ForEach(controller.cueCommands, id: \.command) { item in
                Button(item.label) { onPick(item.command) }
            }
            if controller.cueCommands.isEmpty { Text("No hay cues grabadas") }
            Divider()
            Button("Quitar") { onPick("") }
        } label: {
            Image(systemName: "list.number")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Asignar una cue de STROB3")
    }
}

private struct TriggerRow: View {
    @Environment(ShowController.self) private var controller
    let track: ShowTrack
    let trigger: TrackTrigger

    var body: some View {
        HStack(spacing: 6) {
            Toggle("", isOn: bind(\.enabled)).labelsHidden().controlSize(.small)
            TextField("mm:ss.d", text: Binding(
                get: { formatTime(trigger.timeMs) },
                set: { if let ms = parseClock($0) { controller.updateTrigger(track: track.id, trigger: trigger.id) { $0.timeMs = ms } } }))
                .font(.caption.monospaced())
                .frame(width: 62)
            TextField("Nombre", text: bind(\.name)).frame(width: 90)
            TextField("Comando", text: bind(\.command)).font(.caption.monospaced())
                .help("Cualquier comando de STROB3: go, goto cue 3, group 2 preset 4.1, go seq 2…")
            Button { controller.deleteTrigger(track: track.id, trigger: trigger.id) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.small)
    }

    private func bind<T>(_ key: WritableKeyPath<TrackTrigger, T>) -> Binding<T> {
        Binding(get: { trigger[keyPath: key] },
                set: { v in controller.updateTrigger(track: track.id, trigger: trigger.id) { $0[keyPath: key] = v } })
    }
}

/// "m:ss.d" or "m:ss" or seconds → ms.
private func parseClock(_ text: String) -> Int? {
    let parts = text.split(separator: ":")
    if parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) { return Int((m * 60 + s) * 1000) }
    return Double(text).map { Int($0 * 1000) }
}

/// "HH:MM:SS:FF" → ms at `rate`.
private func parseTimecode(_ text: String, rate: TimecodeRate) -> Int? {
    let p = text.split(separator: ":").compactMap { Int($0) }
    guard p.count == 4 else { return nil }
    let frames = ((p[0] * 3600 + p[1] * 60 + p[2]) * rate.nominal) + p[3]
    return Int((Double(frames) / rate.framesPerSecond * 1000).rounded())
}

/// The running timecode. Its own view: it changes ten times a second, and only these digits should redraw.
private struct TimecodeReadout: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        Text(controller.timecode)
            .font(.system(size: 26, weight: .semibold, design: .monospaced))
            .fixedSize()
    }
}

/// The moving part of a player card: tempo, beat, playhead, waveforms and song blocks. Its own view so
/// only this redraws at UI rate; the name, track and badges above it follow `trackRevision`.
private struct PlayerLive: View {
    @Environment(ShowController.self) private var controller
    let number: Int

    var body: some View {
        let dj = controller.djlink
        if let player = dj.player(number) {
            let position = player.positionMs(at: dj.now)
            let meta = player.metadata
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(player.effectiveBPM.map { String(format: "%.1f BPM", $0) } ?? "— BPM").font(.callout.monospacedDigit())
                    Text(String(format: "%+.1f%%", player.pitch)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    BeatDots(beatInBar: player.lastBeat?.beatInBar ?? player.status?.beatInBar ?? 0)
                    Spacer()
                    Text(position.map(formatTime) ?? "--:--").font(.callout.monospacedDigit())
                    if let bars = player.status?.barsToCue {
                        Text("cue en \(bars)").font(.caption2).foregroundStyle(.orange)
                    }
                }
                WaveformDetailView(player: player, positionMs: position)
                    .frame(height: 38)
                if let structure = meta?.structure {
                    StructureBar(structure: structure, durationMs: (meta?.durationSeconds ?? 0) * 1000, positionMs: position)
                        .frame(height: 16)
                }
                WaveformPreviewView(metadata: meta, positionMs: position)
                    .frame(height: 30)
            }
        }
    }
}
