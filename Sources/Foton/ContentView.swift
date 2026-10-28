import FotonCore
import SwiftUI

/// Right-hand drawer contents.
enum SideDrawer {
    case output, remote, addFixtures, sync, library

    var title: String {
        switch self {
        case .output: "Salida DMX"
        case .remote: "Control remoto"
        case .addFixtures: "Añadir luminarias"
        case .sync: "Tiempo y sincronía"
        case .library: "Open Fixture Library"
        }
    }
}

struct ContentView: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        NavigationSplitView {
            PatchSidebar()
                .navigationSplitViewColumnWidth(min: 240, ideal: 280)
        } detail: {
            VStack(spacing: 0) {
                // Drawers stacked vertically, each split into columns; scrolls when they don't fit.
                WorkspaceView()
                Divider()
                CueBar()
                Divider()
                SpatialBar()
                Divider()
                CommandLineBar()
            }
        }
        .inspector(isPresented: Binding(get: { controller.sideDrawer != nil },
                                        set: { if !$0 { controller.sideDrawer = nil } })) {
            DrawerContainer()
                .inspectorColumnWidth(min: 340, ideal: 420, max: 600)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Vista", selection: Binding(get: { controller.primaryStage }, set: { $0.map(controller.setStage) })) {
                    ForEach(PaneKind.stages, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                .pickerStyle(.segmented)
                .frame(width: 280)
                .help("Vista de escenario principal (⇧⌘P abre Patch). Cada celda puede mostrar otra desde su título.")
            }
            ToolbarItemGroup {
                Button { controller.toggleDrawer(.remote) } label: {
                    Label("Control remoto", systemImage: "dot.radiowaves.left.and.right")
                }
                .help("OSC, MIDI, Companion y control web")
                Button { controller.toggleDrawer(.sync) } label: {
                    Label("Sincronía", systemImage: "clock.arrow.2.circlepath")
                }
                .help("Timecode de salida (Art-Net, MTC, LTC) y MIDI clock")
                OutputStatus()
                ControlGroup {
                    ForEach(PaneKind.panels, id: \.self) { panel in
                        Toggle(isOn: Binding(get: { controller.isVisible(panel) },
                                             set: { _ in controller.togglePane(panel) })) {
                            Label(panel.title, systemImage: panel.icon)
                        }
                        .help("\(panel.title): clic para mostrar u ocultar en un cajón nuevo. ⌥clic para dejar solo este.")
                    }
                }
                .labelStyle(.iconOnly)
            }
        }
        .navigationTitle(controller.showName + (controller.hasUnsavedChanges ? " — Editado" : ""))
    }
}

/// The right-hand drawer: a header with a close button, then the selected panel.
struct DrawerContainer: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        if let drawer = controller.sideDrawer {
            VStack(spacing: 0) {
                HStack {
                    Text(drawer.title).font(.headline)
                    Spacer()
                    Button { controller.sideDrawer = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Cerrar el cajón")
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                Divider()
                switch drawer {
                case .output: OutputSettingsView()
                case .remote: RemoteControlView()
                case .addFixtures: AddFixturePanel()
                case .sync: SyncSettingsView()
                case .library: OFLBrowser()
                }
            }
        }
    }
}

struct OutputStatus: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        let output = controller.show.output
        let active = output.enabled || output.usbEnabled
        let parts = [output.enabled ? output.proto.rawValue + (output.interface.map { " · \($0)" } ?? "") : nil,
                     output.usbEnabled ? "USB U\(output.usbUniverse)" : nil].compactMap { $0 }
        Button { controller.toggleDrawer(.output) } label: {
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
    @State private var interfaces = NetworkInterface.list()
    @State private var devices = EnttecProOutput.availableDevices()

    var body: some View {
        @Bindable var controller = controller
        let output = controller.show.output
        Form {
            Section("Red (Art-Net / sACN)") {
                HStack {
                    Toggle("Enviar por red", isOn: $controller.show.output.enabled)
                    Spacer()
                    Button("Actualizar interfaces") {
                        interfaces = NetworkInterface.list()
                        devices = EnttecProOutput.availableDevices()
                    }
                    .controlSize(.small)
                }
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
            RDMSection()
            if let error = controller.outputError {
                Text(error).foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
    }
}
