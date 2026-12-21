import FotonCore
import SwiftUI

/// Right-hand drawer contents.
enum SideDrawer {
    case output, remote, addFixtures, sync, library, venue, arrange, fixtureTools

    var title: String {
        switch self {
        case .output: "Salida DMX"
        case .remote: "Control remoto"
        case .addFixtures: "Añadir luminarias"
        case .sync: "Tiempo y sincronía"
        case .library: "Open Fixture Library"
        case .venue: "Venue"
        case .arrange: "Disposición"
        case .fixtureTools: "Tipo, clonar y vínculos"
        }
    }
}

struct ContentView: View {
    @Environment(ShowController.self) private var controller
    @State private var designColumns = NavigationSplitViewVisibility.all

    var body: some View {
        // In Show the patch list is hidden (and not drawn), whatever the column was set to in Diseño.
        let columns = Binding(get: { controller.workMode == .show ? .detailOnly : designColumns },
                              set: { if controller.workMode == .design { designColumns = $0 } })
        NavigationSplitView(columnVisibility: columns) {
            PatchSidebar()
                .navigationSplitViewColumnWidth(min: 240, ideal: 280)
        } detail: {
            VStack(spacing: 0) {
                if controller.remote.mapMode { MIDIMapBanner() }
                OutputErrorBanner()
                StartHintBanner()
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
            ToolbarItem(placement: .navigation) {
                Picker("Modo", selection: Binding(get: { controller.workMode }, set: { controller.setWorkMode($0) })) {
                    Text(WorkMode.design.title).tag(WorkMode.design)
                    Text(WorkMode.show.title).tag(WorkMode.show)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .help("Diseño: todo a la vista. Show: solo lo que operas, con su propia distribución y sin la lista de patch (⌥⌘S)")
            }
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
                case .venue: VenueEditor()
                case .arrange: ArrangePanel()
                case .fixtureTools: FixtureToolsPanel()
                }
            }
        }
    }
}

/// Output failures used to hide in the tooltip of an 8-point dot; an operator with no light needs to see why.
struct OutputErrorBanner: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        let output = controller.show.output
        if let error = controller.autosaveError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(.white)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.85))
        }
        if output.enabled || output.usbEnabled, let error = controller.outputError {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(error).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if error.contains(DMXOutput.localNetworkHint),
                   let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
                    Button("Abrir Ajustes") { NSWorkspace.shared.open(url) }
                }
                Button("Configurar salida") { controller.sideDrawer = .output }
            }
            .font(.callout)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.red.opacity(0.85))
        }
    }
}

/// First launch opens a sample show with output off; without this nothing on screen says so.
struct StartHintBanner: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        let output = controller.show.output
        if controller.isDemo, !controller.startHintDismissed, !output.enabled, !output.usbEnabled {
            HStack(spacing: 10) {
                Image(systemName: "lightbulb")
                Text("Show de ejemplo: \(controller.show.fixtures.count) luminarias para probar. La salida DMX está apagada.")
                Spacer()
                Button("Configurar salida") { controller.sideDrawer = .output }
                    .buttonStyle(.borderedProminent)
                Button("Empezar un show vacío") { controller.newShow() }
                Button { controller.startHintDismissed = true } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Ocultar")
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.accentColor.opacity(0.15))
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
        // Click: output settings. Arrow: switch between saved setups.
        Menu {
            if controller.outputPresets.isEmpty {
                Text("Sin configuraciones guardadas")
            }
            ForEach(controller.outputPresets) { preset in
                Button {
                    controller.applyOutputPreset(preset.id)
                } label: {
                    if controller.currentOutputPreset?.id == preset.id {
                        Label(preset.name, systemImage: "checkmark")
                    } else {
                        Text(preset.name)
                    }
                }
            }
            Divider()
            Button("Configurar salida…") { controller.sideDrawer = .output }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(!active ? Color.secondary : (controller.outputError == nil ? .green : .red))
                    .frame(width: 8, height: 8)
                Text(controller.currentOutputPreset?.name ?? (active ? parts.joined(separator: " + ") : "Salida apagada"))
            }
        } primaryAction: {
            controller.toggleDrawer(.output)
        }
        .fixedSize()
        .help(controller.outputError ?? "Clic: configurar salida DMX · flecha: cambiar de configuración guardada")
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
            Section("Rendimiento en vivo") { PerformanceMonitor() }
            OutputPresetsSection()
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
                } else if output.interface == nil, interfaces.count > 1 {
                    Label("Con varias redes (Wi‑Fi y cable), «Automática» puede mandar el DMX por la equivocada. Elige la interfaz de la red de luces.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                ForEach(interfaces.filter(\.isLinkLocal)) { iface in
                    Label {
                        Text("\(iface.name) tiene una IP automática (\(iface.address)): macOS no recibió ninguna. Los nodos Art-Net suelen tener IP fija (2.x.x.x o 10.x.x.x) y no se verán hasta que configures esta interfaz a mano en Ajustes del Sistema → Red, en la misma red que el nodo (por ejemplo 2.0.0.100, máscara 255.0.0.0).")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.caption)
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
                            Text("\(node.shortName.isEmpty ? "Nodo" : node.shortName) · \(node.ip)" + (node.interface.map { " · por \($0)" } ?? ""))
                            Text(node.longName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            if let reported = node.reportedIP {
                                Text("Dice estar en \(reported), pero responde desde \(node.ip): se usa \(node.ip).")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                            Text("Universos Art-Net: " + node.universes.map(String.init).joined(separator: ", ")
                                 + " → en STROB3: " + node.universes.map { String(controller.appUniverse(forPortAddress: $0)) }.joined(separator: ", "))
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

/// Saved output setups: switch between the node, Depence, a USB interface… in one click.
struct OutputPresetsSection: View {
    @Environment(ShowController.self) private var controller
    @State private var naming = false
    @State private var name = ""
    @State private var renaming: OutputPreset?

    var body: some View {
        Section("Configuraciones guardadas") {
            let current = controller.currentOutputPreset
            ForEach(controller.outputPresets) { preset in
                HStack {
                    Image(systemName: current?.id == preset.id ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(current?.id == preset.id ? Color.green : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(preset.name)
                        Text(Self.summary(preset.settings)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if current?.id != preset.id {
                        Button("Usar") { controller.applyOutputPreset(preset.id) }
                    }
                }
                .contextMenu {
                    Button("Actualizar con la salida actual") { controller.updateOutputPreset(preset.id) }
                    Button("Renombrar…") {
                        name = preset.name
                        renaming = preset
                    }
                    Button("Eliminar", role: .destructive) { controller.deleteOutputPreset(preset.id) }
                }
            }
            HStack {
                Button("Guardar la salida actual…") {
                    name = current == nil ? "" : "\(current!.name) 2"
                    naming = true
                }
                Spacer()
                if current == nil, !controller.outputPresets.isEmpty {
                    Text("La salida actual no coincide con ninguna guardada").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Se guardan en la app (sirven para cualquier show). También puedes cambiar desde el indicador de salida en la barra superior.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .alert("Guardar configuración de salida", isPresented: $naming) {
            TextField("Nombre (p. ej. Nodo ArtNet-512, Depence)", text: $name)
            Button("Guardar") { controller.saveOutputPreset(named: name) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Si ya existe una con ese nombre, se actualiza.")
        }
        .alert("Renombrar configuración", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nombre", text: $name)
            Button("Guardar") { if let p = renaming { controller.renameOutputPreset(p.id, to: name) } }
            Button("Cancelar", role: .cancel) {}
        }
    }

    static func summary(_ o: OutputSettings) -> String {
        var parts: [String] = []
        if o.enabled {
            var net = o.proto.rawValue + (o.interface.map { " · \($0)" } ?? "") + " → " + o.host
            if !o.routes.isEmpty { net += " · \(o.routes.count) rutas" }
            parts.append(net)
        }
        if o.usbEnabled { parts.append("USB U\(o.usbUniverse)") }
        return parts.isEmpty ? "Salida apagada" : parts.joined(separator: " + ")
    }
}
