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
        .navigationTitle(controller.fileURL?.deletingPathExtension().lastPathComponent ?? "Foton")
    }
}

struct OutputStatus: View {
    @Environment(ShowController.self) private var controller
    @Binding var showSettings: Bool

    var body: some View {
        let output = controller.show.output
        Button { showSettings = true } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(!output.enabled ? Color.secondary : (controller.outputError == nil ? .green : .red))
                    .frame(width: 8, height: 8)
                Text(output.enabled ? output.proto.rawValue : "Salida apagada")
            }
        }
        .help(controller.outputError ?? "Configurar salida DMX")
    }
}

struct OutputSettingsView: View {
    @Environment(ShowController.self) private var controller
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var controller = controller
        Form {
            Toggle("Enviar DMX", isOn: $controller.show.output.enabled)
            Picker("Protocolo", selection: $controller.show.output.proto) {
                ForEach(DMXProtocol.allCases, id: \.self) { Text($0.rawValue) }
            }
            TextField("Destino IP", text: $controller.show.output.host)
            switch controller.show.output.proto {
            case .artNet:
                Text("255.255.255.255 o 2.255.255.255 para broadcast, o la IP del nodo.")
                    .font(.caption).foregroundStyle(.secondary)
                Stepper("Universo Art-Net del universo 1: \(controller.show.output.artNetOffset)",
                        value: $controller.show.output.artNetOffset, in: 0...32767)
            case .sACN:
                Text("Deja 255.255.255.255 o vacío para multicast (239.255.x.y), o pon la IP del receptor.")
                    .font(.caption).foregroundStyle(.secondary)
                Stepper("Prioridad: \(controller.show.output.sacnPriority)", value: $controller.show.output.sacnPriority, in: 0...200)
            }
            if let error = controller.outputError {
                Text("Error de red: \(error)").foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .toolbar { Button("Listo") { dismiss() } }
        .padding(.bottom)
    }
}
