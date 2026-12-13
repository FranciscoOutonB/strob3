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
                if AbletonLinkService.isAvailable {
                    @Bindable var link = controller.abletonLink
                    Toggle("Ableton Link", isOn: $link.enabled)
                    if link.enabled {
                        LabeledContent("Sesión") {
                            Text(link.peers == 0 ? "sin otras apps" : "\(link.peers) \(link.peers == 1 ? "app" : "apps") conectadas")
                                .foregroundStyle(.secondary)
                        }
                        if let bpm = link.sessionBPM {
                            LabeledContent("Tempo") { Text(String(format: "%.1f BPM", bpm)).monospacedDigit().foregroundStyle(.secondary) }
                        }
                    }
                    Text("Comparte tempo y compás con Live, Resolume, R3NE y cualquier app con Link en la misma red. Un cambio de tempo en Foton (tap, fader, DJ Link o MIDI clock) va a la sesión. Mientras el master de DJ Link manda el beat, Link solo recibe el tempo.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Esta build incluye el SDK de Link (GPL): solo para uso local hasta tener la licencia de Ableton.")
                        .font(.caption2).foregroundStyle(.tertiary)
                } else {
                    Text("Esta build no incluye el SDK de Link. Para usarlo en tu Mac: ./scripts/ableton_link.sh y vuelve a compilar. Mientras tanto, sincroniza Ableton por MIDI clock.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
