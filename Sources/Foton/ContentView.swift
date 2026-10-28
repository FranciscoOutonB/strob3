import FotonCore
import SwiftUI

enum BottomPanel {
    case faders, presets, phasers, executors, hidden
}

enum StageMode: String, CaseIterable {
    case plan = "Planta"
    case scene = "3D"
    case monitor = "DMX"
}

struct ContentView: View {
    @Environment(ShowController.self) private var controller
    @State private var mode: StageMode = .plan
    @State private var bottom: BottomPanel = .faders
    @State private var showOutput = false
    @State private var showRemote = false

    var body: some View {
        NavigationSplitView {
            PatchSidebar()
                .navigationSplitViewColumnWidth(min: 240, ideal: 280)
        } detail: {
            VStack(spacing: 0) {
                switch mode {
                case .plan: PlanView()
                case .scene: Stage3DView(controller: controller)
                case .monitor: DMXMonitorView()
                }
                switch bottom {
                case .faders:
                    Divider()
                    InspectorView()
                case .presets:
                    Divider()
                    PresetPanel()
                case .phasers:
                    Divider()
                    PhaserPanel()
                case .executors:
                    Divider()
                    PlaybackPanel()
                case .hidden:
                    EmptyView()
                }
                Divider()
                CueBar()
                Divider()
                SpatialBar()
                Divider()
                CommandLineBar()
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Vista", selection: $mode) {
                    ForEach(StageMode.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            }
            ToolbarItemGroup {
                PatchToolbarButton()
                Button { showRemote = true } label: { Label("Control remoto", systemImage: "dot.radiowaves.left.and.right") }
                    .help("OSC, MIDI y Companion")
                OutputStatus(showSettings: $showOutput)
                Picker("Panel", selection: $bottom) {
                    Label("Faders", systemImage: "slider.vertical.3").tag(BottomPanel.faders)
                    Label("Presets", systemImage: "square.grid.3x2").tag(BottomPanel.presets)
                    Label("Phasers", systemImage: "waveform.path").tag(BottomPanel.phasers)
                    Label("Executors", systemImage: "slider.horizontal.below.square.filled.and.square").tag(BottomPanel.executors)
                    Label("Ocultar", systemImage: "rectangle.bottomhalf.inset.filled").tag(BottomPanel.hidden)
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .help("Panel inferior: faders, presets, phasers, executors u oculto")
            }
        }
        .sheet(isPresented: $showOutput) { OutputSettingsView() }
        .sheet(isPresented: $showRemote) { RemoteControlView() }
        .navigationTitle(controller.showName + (controller.hasUnsavedChanges ? " — Editado" : ""))
    }
}

struct OutputStatus: View {
    @Environment(ShowController.self) private var controller
    @Binding var showSettings: Bool

    var body: some View {
        let output = controller.show.output
        let active = output.enabled || output.usbEnabled
        let parts = [output.enabled ? output.proto.rawValue + (output.interface.map { " · \($0)" } ?? "") : nil,
                     output.usbEnabled ? "USB U\(output.usbUniverse)" : nil].compactMap { $0 }
        Button { showSettings = true } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(!active ? Color.secondary : (controller.outputError == nil ? .green : .red))
                    .frame(width: 8, height: 8)
                Text(active ? parts.joined(separator: " + ") : "Salida apagada")
            }
        }
        .help(controller.outputError ?? "Configurar salida DMX")
    }
}

struct OutputSettingsView: View {
    @Environment(ShowController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @State private var interfaces = NetworkInterface.list()
    @State private var devices = EnttecProOutput.availableDevices()

    var body: some View {
        @Bindable var controller = controller
        let output = controller.show.output
        Form {
            Section("Red (Art-Net / sACN)") {
                Toggle("Enviar por red", isOn: $controller.show.output.enabled)
                Picker("Interfaz", selection: $controller.show.output.interface) {
                    Text("Automática (la elige el sistema)").tag(String?.none)
                    ForEach(interfaces) { iface in
                        Text("\(iface.name) · \(iface.address)").tag(Optional(iface.name))
                    }
                    if let name = output.interface, !interfaces.contains(where: { $0.name == name }) {
                        Text("\(name) (no conectada)").tag(Optional(name))
                    }
                }
                if let iface = interfaces.first(where: { $0.name == output.interface }) {
                    Text("IP \(iface.address) · máscara \(iface.netmask)").font(.caption).foregroundStyle(.secondary)
                }
                Picker("Protocolo", selection: $controller.show.output.proto) {
                    ForEach(DMXProtocol.allCases, id: \.self) { Text($0.rawValue) }
                }
                HStack {
                    TextField("Destino IP", text: $controller.show.output.host)
                    if let broadcast = interfaces.first(where: { $0.name == output.interface })?.broadcast {
                        Button("Broadcast de la interfaz") { controller.show.output.host = broadcast }
                            .help("Usar \(broadcast)")
                    }
                }
                switch output.proto {
                case .artNet:
                    Text("Broadcast de la red (p. ej. 2.255.255.255) o la IP del nodo.")
                        .font(.caption).foregroundStyle(.secondary)
                    Stepper("Universo Art-Net del universo 1: \(output.artNetOffset)",
                            value: $controller.show.output.artNetOffset, in: 0...32767)
                case .sACN:
                    Text("255.255.255.255 o vacío = multicast (239.255.x.y) por la interfaz elegida, o la IP del receptor.")
                        .font(.caption).foregroundStyle(.secondary)
                    Stepper("Prioridad: \(output.sacnPriority)", value: $controller.show.output.sacnPriority, in: 0...200)
                }
            }
            Section("Ruteo por universo") {
                ForEach(output.routes) { route in
                    HStack {
                        Text("Universo \(route.universe)").frame(width: 100, alignment: .leading)
                        TextField("IP", text: Binding(get: { route.host },
                                                      set: { controller.setRoute(universe: route.universe, host: $0) }))
                        Button { controller.setRoute(universe: route.universe, host: "") } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                HStack {
                    Button("Añadir ruta") {
                        let used = Set(output.routes.map(\.universe))
                        let next = Set(controller.show.fixtures.map(\.universe)).union([1]).sorted().first { !used.contains($0) }
                            ?? (used.max() ?? 0) + 1
                        controller.setRoute(universe: next, host: output.host)
                    }
                    Spacer()
                    Button(controller.discovering ? "Buscando…" : "Buscar nodos Art-Net") { controller.discoverNodes() }
                        .disabled(controller.discovering)
                }
                Text("Los universos sin ruta van al destino general. Buscar nodos envía un ArtPoll por la interfaz elegida.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(controller.nodes) { node in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(node.shortName.isEmpty ? "Nodo" : node.shortName) · \(node.ip)")
                            Text(node.longName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text("Universos Art-Net: " + node.universes.map(String.init).joined(separator: ", ")
                                 + " → en Foton: " + node.universes.map { String(controller.appUniverse(forPortAddress: $0)) }.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Rutear aquí") {
                            for u in node.universes { controller.setRoute(universe: controller.appUniverse(forPortAddress: u), host: node.ip) }
                        }
                        .disabled(node.universes.isEmpty)
                    }
                }
            }
            Section("Interfaz DMX USB") {
                Toggle("Enviar por USB", isOn: $controller.show.output.usbEnabled)
                HStack {
                    Picker("Dispositivo", selection: $controller.show.output.usbDevice) {
                        Text("Ninguno").tag(String?.none)
                        ForEach(devices, id: \.self) { Text(($0 as NSString).lastPathComponent).tag(Optional($0)) }
                        if let d = output.usbDevice, !devices.contains(d) {
                            Text("\((d as NSString).lastPathComponent) (desconectado)").tag(Optional(d))
                        }
                    }
                    Button { devices = EnttecProOutput.availableDevices() } label: { Image(systemName: "arrow.clockwise") }
                        .help("Buscar de nuevo")
                }
                Stepper("Universo que sale por USB: \(output.usbUniverse)", value: $controller.show.output.usbUniverse, in: 1...32768)
                Text("Compatible con Enttec DMX USB Pro y widgets tipo «Pro». Aparecen como /dev/cu.usbserial-…")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = controller.outputError {
                Text(error).foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .toolbar {
            Button("Actualizar interfaces") {
                interfaces = NetworkInterface.list()
                devices = EnttecProOutput.availableDevices()
            }
            Button("Listo") { dismiss() }
        }
        .padding(.bottom)
    }
}

struct PatchToolbarButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: "patch") } label: { Label("Patch", systemImage: "square.grid.4x3.fill") }
            .help("Ventana de patch: mueve las luminarias sobre la matriz de cada universo (⇧⌘P)")
    }
}
