import FotonCore
import SwiftUI

/// OSC, MIDI and Companion settings.
struct RemoteControlView: View {
    @Environment(ShowController.self) private var controller
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var remote = controller.remote
        let ips = NetworkInterface.list()
        Form {
            Section("OSC") {
                Toggle("Recibir OSC", isOn: $remote.oscEnabled)
                LabeledContent("Puerto") {
                    TextField("", value: $remote.oscPort, format: .number.grouping(.never))
                        .frame(width: 70)
                }
                if !ips.isEmpty {
                    Text("Este Mac: " + ips.map { "\($0.address) (\($0.name))" }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = remote.oscError { Text(error).foregroundStyle(.red) }
                LabeledContent("Clientes con feedback") {
                    Text(remote.clients.isEmpty ? "ninguno" : remote.clients.joined(separator: ", "))
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup("Direcciones") {
                    Text("""
                    /foton/go · /foton/back · /foton/off · /foton/clear · /foton/tap
                    /foton/exec/N/go · /foton/exec/N/back · /foton/exec/N/off · /foton/exec/N/level (0–1)
                    /foton/goto cue [lista] · /foton/preset/F/N · /foton/group/N
                    /foton/master (0–1) · /foton/bpm · /foton/blackout [0|1] · /foton/highlight [0|1]
                    /foton/cmd "1 thru 4 at 50" (cualquier comando)
                    Feedback: Foton responde a cada cliente con /foton/state/… (cue, bpm, niveles…).
                    """)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                }
            }
            Section("MIDI") {
                Toggle("Recibir MIDI", isOn: $remote.midiEnabled)
                LabeledContent("Dispositivos") {
                    Text(remote.midiSources.isEmpty ? "ninguno conectado" : remote.midiSources.joined(separator: ", "))
                        .foregroundStyle(.secondary)
                }
                ForEach(remote.midiMap.mappings) { mapping in
                    HStack {
                        Text(mapping.target.label)
                        Spacer()
                        if remote.learning == mapping.target {
                            Text("Mueve un control…").foregroundStyle(.orange)
                        } else {
                            Text(mapping.trigger?.label ?? "—").foregroundStyle(.secondary).monospacedDigit()
                        }
                        Button(remote.learning == mapping.target ? "Cancelar" : "Aprender") {
                            remote.learning = remote.learning == mapping.target ? nil : mapping.target
                        }
                        .disabled(!remote.midiEnabled)
                        Button { remote.clearTrigger(mapping.target) } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless)
                            .disabled(mapping.trigger == nil)
                    }
                }
                Button("Restaurar mapeo por defecto") { remote.resetMIDIMap() }
            }
            Section("Bitfocus Companion") {
                Text("Instala el módulo de la carpeta «companion-module-foton» del proyecto en Companion (modo desarrollador) y apúntalo a la IP de este Mac y al puerto OSC. Trae acciones, feedbacks, variables y presets para Stream Deck.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let activity = remote.lastActivity {
                Text("Último: \(activity)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 640)
        .toolbar { Button("Listo") { dismiss() } }
    }
}
