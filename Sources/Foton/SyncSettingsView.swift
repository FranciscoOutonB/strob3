import FotonCore
import SwiftUI

/// Timecode outputs and MIDI clock.
struct SyncSettingsView: View {
    @Environment(ShowController.self) private var controller
    @State private var devices = SyncService.outputDevices()

    var body: some View {
        @Bindable var sync = controller.sync
        @Bindable var controller = controller
        Form {
            Section("Timecode de salida") {
                LabeledContent("Ahora") {
                    Text(controller.timecode).monospacedDigit().foregroundStyle(.secondary)
                }
                Picker("Cuadros por segundo", selection: $controller.show.showlist.rate) {
                    ForEach(TimecodeRate.allCases, id: \.self) { Text($0.rawValue) }
                }
                Text("Sale el timecode del motor de tiempo: la posición del track de DJ Link más el offset de la showlist.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Art-Net (ArtTimeCode)", isOn: $sync.artTimecode)
                Toggle("MTC por la fuente MIDI «Foton»", isOn: $sync.mtcOut)
                Toggle("LTC por audio", isOn: $sync.ltcOut)
                if sync.ltcOut {
                    HStack {
                        Picker("Salida", selection: $sync.ltcDevice) {
                            Text("Predeterminada del sistema").tag(String?.none)
                            ForEach(devices) { Text($0.name).tag(Optional($0.uid)) }
                        }
                        Button { devices = SyncService.outputDevices() } label: { Image(systemName: "arrow.clockwise") }
                            .help("Buscar salidas de audio")
                    }
                    LabeledContent("Nivel") {
                        Slider(value: $sync.ltcLevel, in: 0.05...1).frame(width: 160)
                    }
                    Text("Usa una salida dedicada (o un canal de tu interfaz) para no mezclar el LTC con la música.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = sync.ltcError { Text(error).foregroundStyle(.red) }
            }
            Section("MIDI clock") {
                Toggle("Enviar MIDI clock por la fuente «Foton»", isOn: $sync.midiClockOut)
                Toggle("Seguir un MIDI clock entrante", isOn: $sync.midiClockIn)
                if sync.midiClockIn {
                    LabeledContent("Entrante") {
                        Text(sync.incomingClockBPM.map { String(format: "%.1f BPM", $0) } ?? "sin señal").foregroundStyle(.secondary)
                    }
                    if !controller.remote.midiEnabled {
                        Text("Activa «Recibir MIDI» en Control remoto para escuchar el clock.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                Text("24 pulsos por tiempo con Start/Stop. Ableton Live, Resolume y la mayoría de apps lo aceptan desde la fuente «Foton».")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Ableton Link") {
                Text("Aún no está integrado: requiere el SDK de Link (C++, con licencia GPL o comercial). Mientras tanto, sincroniza Ableton por MIDI clock en cualquiera de los dos sentidos.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
