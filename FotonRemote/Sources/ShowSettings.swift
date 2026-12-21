import FotonCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension UTType {
    /// Foton's show files: `.foton`, and the `.foton.json` / `.json` the Mac saves.
    static let fotonShow = UTType(importedAs: "com.fran.foton.show", conformingTo: .json)
}

/// A show file for «Exportar» (share sheet, Files, AirDrop to the Mac).
struct ShowDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.fotonShow, .json] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// Settings of the show running on the iPad: the file, the DMX output and the audio.
struct ShowSections: View {
    @Environment(ShowHost.self) private var host
    @Environment(FotonLink.self) private var link
    @Binding var importing: Bool
    @Binding var exportDocument: ShowDocument?
    @AppStorage("show.macAddress") private var macAddress = ""
    @State private var receiving = false

    var body: some View {
        @Bindable var host = host
        Section {
            LabeledContent("Show", value: host.showName)
            if let url = host.fileURL { LabeledContent("Archivo", value: url.lastPathComponent) }
            let show = host.runner.show
            LabeledContent("Contenido", value: "\(show.fixtures.count) luminarias · \(show.cueLists.count) executors · \(show.groups.count) grupos · \(show.presets.count) presets")
            Button("Abrir show…") { importing = true }
            Button("Guardar") { host.save() }.disabled(host.fileURL == nil)
            Button("Exportar…") {
                if let data = try? host.showData() { exportDocument = ShowDocument(data: data) }
            }
            if let message = host.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Show")
        } footer: {
            Text("Abre el .json o .foton que guarda STROB3 en la Mac (Archivos, iCloud Drive o AirDrop). Guardar lo escribe en el mismo archivo, sin perder nada, para que vuelva a abrir igual en la Mac.")
        }

        Section {
            TextField("IP de la Mac (ej. 192.168.1.20 o 192.168.1.20:8080)", text: $macAddress)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button {
                receiving = true
                Task {
                    await host.receive(from: macAddress)
                    receiving = false
                }
            } label: {
                HStack {
                    Text("Recibir el show de la Mac")
                    if receiving { Spacer(); ProgressView() }
                }
            }
            .disabled(macAddress.trimmingCharacters(in: .whitespaces).isEmpty || receiving)
        } header: {
            Text("Recibir de STROB3 (Mac)")
        } footer: {
            Text("En STROB3: Ajustes → Control remoto → control web encendido (puerto 8080 por defecto). La iPad descarga el show abierto en la Mac.")
        }
        .onAppear {
            if macAddress.isEmpty, let mac = link.macHost { macAddress = mac }
        }

        Section {
            Toggle("Mandar DMX", isOn: $host.outputEnabled)
            let o = host.output
            LabeledContent("Protocolo", value: o.proto.rawValue)
            LabeledContent("Destino", value: o.routes.isEmpty ? o.host : "\(o.host) + \(o.routes.count) rutas")
            Picker("Interfaz de red", selection: $host.interface) {
                Text("Automática").tag("")
                ForEach(ShowHost.interfaces()) { i in
                    Text("\(i.name) · \(i.address)").tag(i.name)
                }
            }
            TextField("Destino en vez del del show (vacío = el del show)", text: $host.hostOverride)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if let error = host.outputError { Text(error).font(.footnote).foregroundStyle(.red) }
        } header: {
            Text("Salida DMX")
        } footer: {
            Text("Art-Net o sACN, con el mismo render que STROB3, a 40 cuadros por segundo desde su propio hilo. La interfaz del show es la de la Mac; aquí elige la de la iPad (Wi-Fi o adaptador Ethernet).")
        }

        Section {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let output = host.outputStatistics
                VStack(spacing: 9) {
                    if let render = host.renderMetrics {
                        LabeledContent("Motor") { Text("\(render.hz, specifier: "%.1f") Hz") }
                        LabeledContent("Render medio / pico") {
                            Text("\(render.meanMS, specifier: "%.2f") / \(render.peakMS, specifier: "%.2f") ms")
                        }
                        LabeledContent("Carga del motor") { Text("\(render.load * 100, specifier: "%.1f") %") }
                        ProgressView(value: min(render.load, 1))
                            .tint(render.load >= 1 ? .red : .accentColor)
                    } else { Text("Midiendo el motor…") }
                    Divider()
                    if let timing = output.timing {
                        LabeledContent("Salida DMX") { Text("\(timing.hz, specifier: "%.1f") Hz") }
                        if let jitter = timing.peakJitterMS {
                            LabeledContent("Jitter máximo") { Text("\(jitter, specifier: "%.2f") ms") }
                        }
                    } else { LabeledContent("Salida DMX", value: "Sin muestra") }
                    LabeledContent("Frames enviados", value: "\(output.sent)")
                    LabeledContent("De ellos, repetidos", value: "\(output.repeated)")
                    LabeledContent("Descartados por congestión", value: "\(output.dropped)")
                    LabeledContent("Frames con error", value: "\(output.failed)")
                }
                .monospacedDigit()
            }
        } header: {
            Text("Rendimiento en vivo")
        } footer: {
            Text("La carga indica cuánto de los 25 ms disponibles por cuadro usa el render medio. El jitter mide la mayor desviación del intervalo entre envíos.")
        }

        AudioSection()
    }
}

struct AudioSection: View {
    @Environment(ShowHost.self) private var host
    @State private var inputs: [(uid: String, name: String)] = []

    var body: some View {
        @Bindable var host = host
        Section {
            Picker("Fuente", selection: Binding(get: { host.audioSource }, set: { host.setAudioSource($0) })) {
                ForEach(ShowHost.AudioSource.allCases) { Text($0.rawValue).tag($0) }
            }
            if host.audioSource == .input {
                if inputs.count > 1 {
                    Picker("Entrada", selection: Binding(get: { host.audioInput.currentInput ?? "" }, set: { name in
                        if let uid = inputs.first(where: { $0.name == name })?.uid {
                            host.audioInput.selectInput(uid)
                        }
                    })) {
                        ForEach(inputs, id: \.uid) { Text($0.name).tag($0.name) }
                    }
                } else if let current = host.audioInput.currentInput {
                    LabeledContent("Entrada", value: current)
                }
            }
            if host.audioSource == .osc {
                TextField("Puerto OSC", value: $host.oscBandsPort, format: .number.grouping(.never))
                    .keyboardType(.numberPad)
            }
            if host.audioSource != .off {
                AudioMeter(bands: host.bands, hits: host.hits).frame(height: 70)
            }
            LabeledContent("Reglas de audio del show", value: "\(host.audioLinkCount)")
            if let error = host.audioError { Text(error).font(.footnote).foregroundStyle(.red) }
        } header: {
            Text("Audio reactivo")
        } footer: {
            Text(host.audioSource == .osc
                 ? "En el plugin R3NE Bands, manda a la IP de esta iPad y a este puerto."
                 : "Las bandas mueven las reglas de audio del show (dimmers de grupos, executors, phasers, master, blinder, strobe, GO), igual que en STROB3.")
        }
        .onAppear { refreshInputs() }
        .onChange(of: host.audioSource) { _, _ in refreshInputs() }

        Section {
            @Bindable var link = host.abletonLink
            if AbletonLinkService.usesSettingsPane {
                // Ableton's guidelines: a row named «Ableton Link» with its state, opening their settings pane.
                NavigationLink {
                    AbletonLinkPane(service: host.abletonLink)
                        .navigationTitle("Ableton Link")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    LabeledContent("Ableton Link", value: link.enabled ? "Activado" : "Desactivado")
                }
            } else if AbletonLinkService.isAvailable {
                Toggle("Ableton Link", isOn: $link.enabled)
            } else {
                Text("Esta compilación no incluye Ableton Link.").foregroundStyle(.secondary)
            }
            if link.enabled {
                LabeledContent("Apps en la sesión", value: "\(link.peers)")
                if let bpm = link.sessionBPM { LabeledContent("Tempo", value: String(format: "%.1f BPM", bpm)) }
            }
        } header: {
            Text("Sincronía")
        } footer: {
            Text("Ableton Link comparte tempo y fase con Live, Resolume, R3NE y otras apps en la misma red.")
        }
    }

    private func refreshInputs() {
        inputs = host.audioInput.inputs.map { ($0.uid, $0.portName) }
    }
}

/// Low / mid / high / level bars, with a flash on detected hits.
struct AudioMeter: View {
    var bands: AudioBands
    var hits: Set<AudioBand>

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            bar("Graves", bands.low, hit: hits.contains(.kick))
            bar("Medios", bands.mid, hit: hits.contains(.hit))
            bar("Agudos", bands.high, hit: hits.contains(.hat))
            bar("Nivel", bands.level, hit: false)
        }
    }

    private func bar(_ label: String, _ value: Double, hit: Bool) -> some View {
        VStack(spacing: 2) {
            GeometryReader { geo in
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.08))
                    RoundedRectangle(cornerRadius: 3).fill(hit ? Color.white : Color.green)
                        .frame(height: geo.size.height * min(max(value, 0), 1))
                }
            }
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

extension View {
    /// Open / export of show files, attached outside the Form (pickers inside a Form section don't present).
    func showFilePickers(host: ShowHost, importing: Binding<Bool>, exportDocument: Binding<ShowDocument?>) -> some View {
        self
            .fileImporter(isPresented: importing, allowedContentTypes: [.fotonShow, .json]) { result in
                if case .success(let url) = result { host.open(url) }
            }
            .fileExporter(isPresented: Binding(get: { exportDocument.wrappedValue != nil },
                                               set: { if !$0 { exportDocument.wrappedValue = nil } }),
                          document: exportDocument.wrappedValue, contentType: .json,
                          defaultFilename: "\(host.showName).foton") { _ in }
    }
}

/// Ableton's own Link settings pane, from LinkKit.
struct AbletonLinkPane: UIViewControllerRepresentable {
    let service: AbletonLinkService

    func makeUIViewController(context: Context) -> UIViewController {
        #if canImport(LinkKit)
        service.makeSettingsController() ?? UIViewController()
        #else
        UIViewController()
        #endif
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}
