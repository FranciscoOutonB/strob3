import FotonCore
import SwiftUI

/// Bottom bar: markers (named points heads follow), their movement, and the masters.
struct SpatialBar: View {
    @Environment(ShowController.self) private var controller
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        let markers = controller.show.markers
        let marker = controller.activeMarker ?? markers[0]
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("Marcador", selection: Binding(get: { controller.activeMarkerID }, set: { controller.activeMarkerID = $0 })) {
                    ForEach(Array(markers.enumerated()), id: \.element.id) { n, m in
                        Text("\(n + 1) \(m.name)").tag(m.id)
                    }
                }
                .fixedSize()
                .help("Marcador activo: lo mueves en la planta y es al que se ponen a seguir las luminarias")
                Circle().fill(Color(hue: marker.hue, saturation: 0.9, brightness: 1)).frame(width: 10, height: 10)
                Button { controller.addMarker() } label: { Image(systemName: "plus") }
                    .help("Nuevo marcador")
                Menu {
                    Button("Renombrar…") {
                        newName = marker.name
                        renaming = true
                    }
                    Button("Eliminar", role: .destructive) { controller.deleteMarker(marker.id) }
                        .disabled(marker.id == Marker.mainID)
                } label: { Image(systemName: "ellipsis") }
                    .menuIndicator(.hidden)
                    .fixedSize()
                axis("X", \.x, marker)
                axis("Y", \.y, marker)
                axis("Z", \.z, marker)
                Button("Seguir") { controller.followSelected() }
                    .help("Las luminarias seleccionadas siguen a «\(marker.name)» (en el programmer) · ⌘T")
                    .disabled(controller.selection.isEmpty)
                Button("Dejar de seguir") { controller.stopFollowingSelected() }
                    .help("Las seleccionadas se quedan apuntando donde están ahora · ⇧⌘T")
                    .disabled(!controller.selectionFollows)
                Button("Apuntar") { controller.aimSelected(at: controller.markerPositions[marker.id] ?? marker.spatial.center) }
                    .help("Apunta una vez al marcador y se queda fijo")
                    .disabled(controller.selection.isEmpty)
                Spacer()
            }
            HStack(spacing: 16) {
                Picker("Movimiento", selection: Binding(get: { marker.spatial.effect },
                                                         set: { v in controller.updateMarker(marker.id) { $0.spatial.effect = v } })) {
                    ForEach(TargetEffect.allCases, id: \.self) { Text($0.rawValue) }
                }
                .frame(width: 190)
                if marker.spatial.effect != .none {
                    HStack(spacing: 6) {
                        Text("Radio").fixedSize()
                        Slider(value: Binding(get: { marker.spatial.radius },
                                              set: { v in controller.updateMarker(marker.id) { $0.spatial.radius = v } }),
                               in: 0.2...8).frame(width: 80)
                    }
                    HStack(spacing: 6) {
                        Text("Vel.").fixedSize()
                        Slider(value: Binding(get: { marker.spatial.speed },
                                              set: { v in controller.updateMarker(marker.id) { $0.spatial.speed = v } }),
                               in: 0.01...1.5).frame(width: 80)
                    }
                }
                Spacer()
                TempoControl()
                HStack(spacing: 6) {
                    Text("Velocidad").fixedSize()
                    Slider(value: Binding(get: { controller.speedMaster }, set: { controller.perform(.speed($0)) }), in: 0...2).frame(width: 80)
                        .help("Master de velocidad de phasers y marcadores: \(Int(controller.speedMaster * 100))%")
                        .midiMappable(.speed)
                    Button("1×") { controller.perform(.speed(1)) }.controlSize(.small)
                }
                HStack(spacing: 6) {
                    Text("Master").fixedSize()
                    Slider(value: Binding(get: { controller.grandMaster }, set: { controller.perform(.master($0)) }), in: 0...1).frame(width: 100)
                        .midiMappable(.master)
                }
                Toggle("Blackout", isOn: Binding(get: { controller.blackout }, set: { controller.perform(.blackout($0)) }))
                    .toggleStyle(.button)
                    .tint(.red)
                    .midiMappable(.blackout)
            }
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .alert("Renombrar marcador", isPresented: $renaming) {
            TextField("Nombre", text: $newName)
            Button("Guardar") { controller.updateMarker(marker.id) { $0.name = newName } }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func axis(_ label: String, _ key: WritableKeyPath<Vec3, Double>, _ marker: Marker) -> some View {
        let binding = Binding<Double>(
            get: { marker.spatial.center[keyPath: key] },
            set: { value in
                var c = marker.spatial.center
                c[keyPath: key] = value
                controller.setMarkerCenter(marker.id, c)
            }
        )
        return HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            TextField(label, value: binding, format: .number.precision(.fractionLength(1)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 52)
            if key == \Vec3.y {
                Stepper("", value: binding, step: 0.25).labelsHidden()
            }
        }
    }
}

struct DMXMonitorView: View {
    @Environment(ShowController.self) private var controller
    @State private var universe = 1

    var body: some View {
        let universes = Set(controller.show.fixtures.map(\.universe)).sorted()
        let frame = controller.frames[universe] ?? [UInt8](repeating: 0, count: 512)
        let owners = ownerMap()
        VStack(alignment: .leading) {
            PerformanceMonitor()
            Picker("Universo", selection: $universe) {
                ForEach(universes.isEmpty ? [1] : universes, id: \.self) { Text("Universo \($0)").tag($0) }
            }
            .frame(width: 200)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(38), spacing: 2), count: 24), spacing: 2) {
                    ForEach(0..<512, id: \.self) { i in
                        let value = frame[i]
                        VStack(spacing: 0) {
                            Text("\(i + 1)").font(.system(size: 8)).foregroundStyle(.secondary)
                            Text("\(value)").font(.system(size: 11, design: .monospaced))
                        }
                        .frame(width: 38, height: 30)
                        .background(Color.accentColor.opacity(Double(value) / 255 * 0.7))
                        .background(owners[i + 1] != nil ? Color.secondary.opacity(0.12) : .clear)
                        .help(owners[i + 1] ?? "Libre")
                    }
                }
            }
        }
        .padding()
        .onAppear { controller.frameViewers += 1 }
        .onDisappear { controller.frameViewers -= 1 }
    }

    private func ownerMap() -> [Int: String] {
        var map: [Int: String] = [:]
        for f in controller.show.fixtures where f.universe == universe {
            for (i, ch) in f.mode.channels.enumerated() where f.address + i <= 512 {
                map[f.address + i] = "\(f.name): \(ch.name)"
            }
        }
        return map
    }
}

/// Blinks on the beat. Its own view so only the dot redraws at UI rate, not the BPM field next to it.
struct BeatLight: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        Circle()
            .fill(Color.orange.opacity(controller.beatPhase < 0.15 ? 1 : 0.2))
            .frame(width: 10, height: 10)
    }
}

/// BPM field, Tap button and a light that blinks on the beat.
struct TempoControl: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        HStack(spacing: 6) {
            BeatLight()
            TextField("BPM", value: Binding(get: { controller.liveBPM }, set: { controller.perform(.setBPM($0)) }),
                      format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 50)
            Text("BPM").foregroundStyle(.secondary)
            Button("Tap") { controller.perform(.tap) }
                .help("Toca al ritmo para fijar el tempo (también ⌥⌘T, OSC /foton/tap o MIDI)")
                .midiMappable(.tap)
        }
    }
}


/// Sample only while visible, independently of channel-grid redraws.
struct PerformanceMonitor: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let render = controller.renderMetrics
            let output = controller.outputStatistics
            let timing = output.timing
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("Motor", systemImage: "cpu").bold()
                    if let render {
                        Text("\(render.hz, specifier: "%.1f") Hz")
                        Text("Media \(render.meanMS, specifier: "%.2f") ms")
                        Text("Pico \(render.peakMS, specifier: "%.2f") ms")
                        Spacer()
                        Text("Carga \(render.load * 100, specifier: "%.1f") %")
                            .foregroundStyle(render.load >= 1 ? Color.red : .primary)
                    } else { Text("Midiendo…") }
                }
                let load = render?.load ?? 0
                GeometryReader { size in
                    Capsule().fill(.secondary.opacity(0.2))
                        .overlay(alignment: .leading) {
                            Capsule().fill(load >= 1 ? Color.red : load >= 0.8 ? .orange : .green)
                                .frame(width: size.size.width * min(load, 1))
                        }
                }
                .frame(height: 5)
                .accessibilityHidden(true)
                .help("Porcentaje del tiempo disponible por cuadro que consume el render medio.")
                HStack {
                    Label("Salida", systemImage: "waveform").bold()
                    if let timing {
                        Text("\(timing.hz, specifier: "%.1f") Hz")
                        if let jitter = timing.peakJitterMS {
                            Text("Jitter máx. \(jitter, specifier: "%.2f") ms")
                        }
                    } else { Text("Sin muestra de salida") }
                }
                Text("Enviados \(output.sent)  ·  Repetidos \(output.repeated)  ·  Descartados \(output.dropped)  ·  Errores \(output.failed)")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .monospacedDigit()
        }
    }
}
