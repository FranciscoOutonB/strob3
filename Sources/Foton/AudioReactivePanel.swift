import FotonCore
import SwiftUI

/// Music → light: live band meters and the links from bands to dimmers, executors, phasers and hits.
struct AudioReactivePanel: View {
    @Environment(ShowController.self) private var controller
    @State private var devices = AudioInput.devices()

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            source
                .frame(width: 250)
                .padding(10)
            Divider()
            links
        }
        .background(.background)
    }

    private var source: some View {
        @Bindable var controller = controller
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Fuente", selection: Binding(get: { controller.audioSource }, set: { controller.setAudioSource($0) })) {
                ForEach(ShowController.AudioSource.allCases, id: \.self) { Text($0.rawValue) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            switch controller.audioSource {
            case .djlink:
                Text("Graves, medios y agudos de la waveform de rekordbox del player que manda el tiempo, sin retraso ni ruido de sala.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("Adelanto").font(.caption)
                    Slider(value: $controller.audioLookaheadMs, in: 0...150).frame(width: 100)
                    Text("\(Int(controller.audioLookaheadMs)) ms").font(.caption.monospacedDigit())
                }
                .help("Lee la música un poco antes para compensar la latencia de la salida de luz")
            case .input:
                HStack {
                    Picker("Entrada", selection: Binding(get: { controller.audioInputDevice }, set: { controller.setAudioInputDevice($0) })) {
                        Text("Predeterminada").tag(String?.none)
                        ForEach(devices) { Text($0.name).tag(Optional($0.uid)) }
                    }
                    Button { devices = AudioInput.devices() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                }
                Text("Interfaz, micrófono o BlackHole (para tomar la salida de otra app). Se ajusta solo al volumen.")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = controller.audioInputError { Text(error).font(.caption).foregroundStyle(.red) }
            case .osc:
                OSCBandsStatus()
            }
            BandMeters(bands: controller.liveBands, hits: controller.liveHits)
        }
    }

    private var links: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Enlaces").font(.headline)
                Spacer()
                Menu("Añadir") {
                    Button("Graves → dimmer de un grupo") { add(.low, defaultGroupTarget) }
                    Button("Kick → blinder") { add(.kick, .blinder) }
                    Button("Kick → strobe") { add(.kick, .strobe) }
                    Button("Agudos → tamaño de un phaser") { add(.high, controller.show.phasers.first.map { .phaserSize($0.id) } ?? .master) }
                    Button("Nivel → master") { add(.level, .master) }
                    Button("Golpe → GO de una lista") { add(.hit, controller.show.cueLists.first.map { .go($0.id) } ?? .blinder) }
                }
                .fixedSize()
            }
            if controller.show.audioLinks.isEmpty {
                Text("Sin enlaces. Añade uno: por ejemplo graves al dimmer de tus barras, o el kick a un blinder.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(controller.show.audioLinks) { link in
                        AudioLinkRow(link: link)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var defaultGroupTarget: AudioTarget {
        controller.show.groups.first.map { .groupDimmer($0.id, cells: []) } ?? .master
    }

    private func add(_ source: AudioBand, _ target: AudioTarget) {
        var link = AudioLink(source: source, target: target)
        if case .groupDimmer = target { link.min = 0.15 }
        controller.addAudioLink(link)
    }
}

/// Bars for the four bands and lights for hits.
struct BandMeters: View {
    let bands: AudioBands
    let hits: Set<AudioBand>

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach([AudioBand.low, .mid, .high, .level], id: \.self) { band in
                HStack(spacing: 6) {
                    Text(band.label).font(.caption).frame(width: 52, alignment: .leading)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.15))
                            Capsule().fill(color(band)).frame(width: geo.size.width * bands.value(band))
                        }
                    }
                    .frame(height: 8)
                }
            }
            HStack(spacing: 10) {
                ForEach([AudioBand.kick, .hat, .hit], id: \.self) { band in
                    HStack(spacing: 4) {
                        Circle().fill(hits.contains(band) ? Color.orange : Color.secondary.opacity(0.2)).frame(width: 10, height: 10)
                        Text(band == .kick ? "Kick" : band == .hat ? "Hats" : "Golpe").font(.caption2)
                    }
                }
            }
        }
    }

    private func color(_ band: AudioBand) -> Color {
        switch band {
        case .low: .red
        case .mid: .green
        case .high: .blue
        default: .white
        }
    }
}

private struct AudioLinkRow: View {
    @Environment(ShowController.self) private var controller
    let link: AudioLink
    @State private var expanded = false
    @State private var cellsText = ""

    var body: some View {
        let value = controller.liveLinkValues[link.id] ?? 0
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Toggle("", isOn: binding(\.enabled)).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                Picker("", selection: binding(\.source)) {
                    ForEach(AudioBand.allCases, id: \.self) { Text($0.label) }
                }
                .labelsHidden()
                .frame(width: 170)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Menu(targetLabel(link.target)) { targetMenu }
                    .frame(maxWidth: 260)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.15))
                        Capsule().fill(Color.orange).frame(width: geo.size.width * min(max(value, 0), 1))
                    }
                }
                .frame(width: 70, height: 8)
                Button { expanded.toggle() } label: { Image(systemName: expanded ? "chevron.up" : "slider.horizontal.3") }
                    .buttonStyle(.borderless)
                Button { controller.deleteAudioLink(link.id) } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.borderless)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 3) {
                    if !link.source.isTrigger {
                        slider("Ganancia", \.gain, 0...4, format: "%.1f×")
                        slider("Umbral", \.threshold, 0...0.9, format: "%.2f")
                    } else {
                        slider("Sensibilidad", \.sensitivity, 0...1, format: "%.2f")
                    }
                    slider("Mínimo", \.min, 0...2, format: "%.2f")
                    slider("Máximo", \.max, 0...2, format: "%.2f")
                    slider("Ataque", \.attack, 0...0.5, format: "%.2f s")
                    slider("Caída", \.release, 0...2, format: "%.2f s")
                    if case .groupDimmer(let group, let cells) = link.target {
                        HStack {
                            Text("Celdas").font(.caption)
                            TextField("todas (p. ej. 1-6, 9)", text: $cellsText)
                                .frame(width: 160)
                                .onSubmit {
                                    controller.updateAudioLink(link.id) { $0.target = .groupDimmer(group, cells: Self.parseCells(cellsText)) }
                                }
                                .onAppear { cellsText = cells.map(String.init).joined(separator: ", ") }
                        }
                    }
                }
                .font(.caption)
                .padding(.leading, 30)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }

    @ViewBuilder
    private var targetMenu: some View {
        let show = controller.show
        Section("Dimmer de grupo") {
            ForEach(show.groups) { g in Button(g.name) { set(.groupDimmer(g.id, cells: [])) } }
        }
        Section("Nivel de executor") {
            ForEach(Array(show.cueLists.enumerated()), id: \.element.id) { n, l in Button("\(n + 1) \(l.name)") { set(.executorLevel(l.id)) } }
        }
        Section("Phaser") {
            ForEach(show.phasers) { p in
                Button("\(p.name): tamaño") { set(.phaserSize(p.id)) }
                Button("\(p.name): velocidad") { set(.phaserSpeed(p.id)) }
            }
        }
        Section("Golpes") {
            Button("Blinder") { set(.blinder) }
            Button("Strobe") { set(.strobe) }
            ForEach(Array(show.cueLists.enumerated()), id: \.element.id) { n, l in Button("GO \(n + 1) \(l.name)") { set(.go(l.id)) } }
        }
        Button("Master") { set(.master) }
    }

    private func set(_ target: AudioTarget) {
        controller.updateAudioLink(link.id) { $0.target = target }
    }

    private func targetLabel(_ target: AudioTarget) -> String {
        let show = controller.show
        func list(_ id: UUID) -> String { show.cueLists.firstIndex { $0.id == id }.map { "\($0 + 1) \(show.cueLists[$0].name)" } ?? "lista" }
        switch target {
        case .groupDimmer(let id, let cells):
            let name = show.groups.first { $0.id == id }?.name ?? "grupo"
            return "Dimmer \(name)" + (cells.isEmpty ? "" : " · celdas \(cells.map(String.init).joined(separator: ","))")
        case .executorLevel(let id): return "Nivel executor \(list(id))"
        case .phaserSize(let id): return "Tamaño \(show.phasers.first { $0.id == id }?.name ?? "phaser")"
        case .phaserSpeed(let id): return "Velocidad \(show.phasers.first { $0.id == id }?.name ?? "phaser")"
        case .master: return "Master"
        case .blinder: return "Blinder"
        case .strobe: return "Strobe"
        case .go(let id): return "GO \(list(id))"
        }
    }

    private func slider(_ title: String, _ key: WritableKeyPath<AudioLink, Double>, _ range: ClosedRange<Double>, format: String) -> some View {
        HStack {
            Text(title).frame(width: 72, alignment: .leading)
            Slider(value: binding(key), in: range).frame(width: 180)
            Text(String(format: format, link[keyPath: key])).monospacedDigit().frame(width: 60, alignment: .leading)
        }
    }

    private func binding<T>(_ key: WritableKeyPath<AudioLink, T>) -> Binding<T> {
        Binding(get: { controller.show.audioLinks.first { $0.id == link.id }?[keyPath: key] ?? link[keyPath: key] },
                set: { v in controller.updateAudioLink(link.id) { $0[keyPath: key] = v } })
    }

    /// "1-6, 9" → [1, 2, 3, 4, 5, 6, 9].
    static func parseCells(_ text: String) -> [Int] {
        text.split(whereSeparator: { $0 == "," || $0 == " " }).flatMap { part -> [Int] in
            let bounds = part.split(separator: "-").compactMap { Int($0) }
            if bounds.count == 2, bounds[0] <= bounds[1] { return Array(bounds[0]...bounds[1]) }
            return bounds.count == 1 ? bounds : []
        }
    }
}

/// R3NE Bands (Ableton Live plugin) over OSC: where to send, and whether packets are arriving.
private struct OSCBandsStatus: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        let remote = controller.remote
        VStack(alignment: .leading, spacing: 4) {
            Text("Bandas del plugin R3NE Bands en Ableton Live. En el plugin pon 127.0.0.1:\(String(remote.oscPort)) (o la IP de esta Mac). Si R3NE también corre, usa una segunda instancia del plugin: R3NE escucha en el 9000.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !remote.oscEnabled {
                HStack {
                    Text("OSC está apagado").font(.caption).foregroundStyle(.orange)
                    Button("Activar OSC") { remote.oscEnabled = true }.controlSize(.small)
                }
            } else if let error = remote.oscError {
                Text(error).font(.caption).foregroundStyle(.red)
            } else {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    let age = remote.oscBands.age()
                    let receiving = age.map { $0 < OSCBandsInput.timeout } ?? false
                    HStack(spacing: 6) {
                        Circle().fill(receiving ? Color.green : .secondary).frame(width: 7, height: 7)
                        Text(receiving ? "Recibiendo en el puerto \(String(remote.oscPort))"
                             : age == nil ? "Esperando bandas en el puerto \(String(remote.oscPort))…"
                             : "Sin bandas desde hace \(Int(age ?? 0)) s (¿Send apagado o Live parado?)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
