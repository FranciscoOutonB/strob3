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
                        if dj.players.isEmpty {
                            Text("Esperando players… (CDJs en la misma red, con Link activado)")
                                .font(.callout).foregroundStyle(.secondary).padding()
                        }
                        ForEach(dj.players, id: \.number) { PlayerCard(player: $0) }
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
        .frame(height: InspectorView.height + 70)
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
                Text("Automática").tag(String?.none)
                ForEach(NetworkInterface.list()) { Text("\($0.name) · \($0.address)").tag(Optional($0.name)) }
            }
            .disabled(dj.simulate)
            if let message = dj.message {
                Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(4)
            }
            Spacer(minLength: 0)
        }
    }
}

/// One CDJ: number, state badges, tempo, beat in bar, track, waveform with cues and playhead.
private struct PlayerCard: View {
    @Environment(ShowController.self) private var controller
    let player: DJPlayer

    var body: some View {
        let dj = controller.djlink
        let position = player.positionMs(at: dj.now)
        let meta = player.metadata
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("\(player.number)").font(.title2.bold().monospacedDigit())
                VStack(alignment: .leading, spacing: 0) {
                    Text(player.name.isEmpty ? "Player" : player.name).font(.caption.bold())
                    Text(player.ip).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                badge("MASTER", player.isMaster, .orange)
                badge("ON AIR", player.isOnAir, .red)
                badge(player.isPlaying ? "▶" : "❚❚", true, player.isPlaying ? .green : .gray)
            }
            Text(meta?.title ?? (player.trackKey == nil ? "Sin track" : "Cargando metadata…"))
                .font(.callout.bold()).lineLimit(1)
            Text([meta?.artist, meta?.key].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
            WaveformPreviewView(metadata: meta, positionMs: position)
                .frame(height: 30)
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
            guard let m = player.metadata, let position = positionMs, !m.waveformDetail.isEmpty else { return }
            let start = Double(position) - Self.windowMs / 2
            let pxPerMs = size.width / Self.windowMs
            let mid = size.height / 2
            let step = max(1, Int((Self.windowMs * 0.15) / Double(size.width)))
            var segment = max(0, Int(start * 0.15))
            let last = min(m.waveformDetail.count - 1, Int((start + Self.windowMs) * 0.15))
            while segment <= last {
                let byte = m.waveformDetail[segment]
                let h = CGFloat(byte & 0x1F) / 31 * mid
                let white = Double(byte >> 5) / 7
                let x = (Double(segment) / 0.15 - start) * pxPerMs
                ctx.fill(Path(CGRect(x: x, y: mid - h, width: max(CGFloat(step) / 0.15 * pxPerMs, 1), height: h * 2)),
                         with: .color(Color(red: 0.3 + 0.7 * white, green: 0.55 + 0.45 * white, blue: 1)))
                segment += step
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

    var body: some View {
        let showlist = controller.show.showlist
        let track = controller.currentShowTrack
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(controller.timecode).font(.system(size: 26, weight: .semibold, design: .monospaced))
                Spacer()
                Picker("", selection: Binding(get: { showlist.rate }, set: { r in controller.show.showlist.rate = r })) {
                    ForEach(TimecodeRate.allCases, id: \.self) { Text($0.rawValue + " fps").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            HStack {
                Picker("Fuente", selection: Binding(get: { showlist.source }, set: { s in controller.show.showlist.source = s })) {
                    Text("Master").tag(TimeSource.master)
                    ForEach(1...6, id: \.self) { Text("Player \($0)").tag(TimeSource.player($0)) }
                }
                .fixedSize()
                Toggle("Seguir BPM", isOn: Binding(get: { showlist.followMasterBPM }, set: { v in controller.show.showlist.followMasterBPM = v }))
                    .help("El tempo del show y los phasers en BPM siguen al player master, alineados al compás")
                Toggle("Triggers", isOn: Binding(get: { showlist.triggersEnabled }, set: { v in controller.show.showlist.triggersEnabled = v }))
            }
            .controlSize(.small)
            Text(controller.timeSourceDescription).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if let last = controller.lastTrigger {
                Text("Último trigger: \(last)").font(.caption).foregroundStyle(.orange).lineLimit(1)
            }
            Divider()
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
        .padding(10)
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
                .help("Cualquier comando de Foton: go, goto cue 3, group 2 preset 4.1, go seq 2…")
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
