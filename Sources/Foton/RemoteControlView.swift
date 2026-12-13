import FotonCore
import SwiftUI

/// OSC, MIDI and Companion settings.
struct RemoteControlView: View {
    @Environment(ShowController.self) private var controller

    static let extraTargets: [MIDITarget] = [.strobe, .blinder, .chase, .pulse, .sparkle, .kill]
        + FlashColor.allCases.map { MIDITarget.colorFlash($0) }
        + (1...8).flatMap { [MIDITarget.execGo($0), .execLevel($0), .execFlash($0), .execOff($0)] }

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
                Toggle("Pedir aprobación a equipos nuevos", isOn: $remote.oscAccess.requireApproval)
                    .help("Apagado, cualquier equipo de la red puede controlar el show por OSC")
                ForEach(remote.oscAccess.pending, id: \.self) { ip in
                    HStack {
                        Label("\(ip) quiere controlar el show", systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Permitir") { remote.oscAccess.allow(ip) }
                        Button("Bloquear", role: .destructive) { remote.oscAccess.block(ip) }
                    }
                }
                if !remote.oscAccess.allowed.isEmpty || !remote.oscAccess.blocked.isEmpty {
                    DisclosureGroup("Equipos aprobados y bloqueados") {
                        ForEach(remote.oscAccess.allowed.sorted(), id: \.self) { ip in
                            HStack {
                                Label(ip, systemImage: "checkmark.circle").foregroundStyle(.green)
                                Spacer()
                                Button("Quitar") { remote.oscAccess.forget(ip) }
                            }
                        }
                        ForEach(remote.oscAccess.blocked.sorted(), id: \.self) { ip in
                            HStack {
                                Label(ip, systemImage: "nosign").foregroundStyle(.secondary)
                                Spacer()
                                Button("Quitar") { remote.oscAccess.forget(ip) }
                            }
                        }
                    }
                }
                Text("Este Mac aparece en el iPad como «\(RemoteControl.bonjourName)». Los equipos nuevos quedan en espera hasta que los apruebes aquí; este mismo Mac (Companion local) siempre puede.")
                    .font(.caption).foregroundStyle(.secondary)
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
                    /foton/exec/N/flash [1|0] · /foton/exec/N/swap [1|0] (mientras se mantiene)
                    /foton/strobe 16 · /foton/chase 8 (0 apaga) · /foton/blinder [0|1] · /foton/fxoff
                    /foton/pulse 4 · /foton/sparkle 8 (0 apaga) · /foton/kill [0|1] · /foton/fxcolor rojo ("" apaga)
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
                HStack {
                    Menu("Añadir control") {
                        ForEach(Self.extraTargets.filter { t in !remote.midiMap.mappings.contains { $0.target == t } }, id: \.self) { t in
                            Button(t.label) {
                                remote.midiMap.mappings.append(MIDIMapping(t, nil))
                                remote.learning = t
                            }
                        }
                    }
                    .fixedSize()
                    Menu("Plantilla") {
                        Button("Estándar (notas 60–66, CC 1–4 y 7)") { remote.loadMIDIPreset(.standard) }
                        Button("Akai APC mini mk2") { remote.loadMIDIPreset(.apcMiniMk2) }
                    }
                    .fixedSize()
                    Spacer()
                    Text(remote.midiMap.name).foregroundStyle(.secondary)
                }
                Toggle("Feedback a los LEDs del controlador", isOn: $remote.midiMap.feedback)
                if remote.midiMap.feedback {
                    HStack {
                        LabeledContent("Encendido") {
                            TextField("", value: $remote.midiMap.feedbackOn, format: .number).frame(width: 44)
                        }
                        LabeledContent("Apagado") {
                            TextField("", value: $remote.midiMap.feedbackOff, format: .number).frame(width: 44)
                        }
                        LabeledContent("Canal") {
                            TextField("igual", value: $remote.midiMap.feedbackChannel, format: .number).frame(width: 44)
                        }
                    }
                    TextField("Solo a dispositivos que contengan…", text: $remote.midiFeedbackDevice)
                    Text("Los botones se encienden con el estado de STROB3 (executor activo, flash, blackout, strobe…). Los valores son la velocidad de nota: en controladores con pads de color eligen el color.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Control web") {
                Toggle("Servir página de control para el teléfono", isOn: $remote.webEnabled)
                LabeledContent("Puerto") {
                    TextField("", value: $remote.webPort, format: .number.grouping(.never)).frame(width: 70)
                }
                if remote.webEnabled {
                    ForEach(WebRemote.urls(port: remote.webPort, key: remote.webKey), id: \.self) { url in
                        HStack(alignment: .top) {
                            if let destination = URL(string: url) { Link(url, destination: destination) } else { Text(url) }
                            Spacer()
                            if let qr = QRCode.image(url) {
                                Image(nsImage: qr).interpolation(.none).resizable().frame(width: 96, height: 96)
                            }
                        }
                    }
                    LabeledContent("Clave") {
                        HStack {
                            Text(remote.webKey).font(.body.monospaced()).textSelection(.enabled)
                            Button("Nueva") { remote.webKey = RemoteControl.newWebKey() }
                                .help("Invalida los enlaces anteriores: los teléfonos tendrán que abrir el nuevo")
                        }
                    }
                    Text("Escanea el código o abre el enlace desde un teléfono en la misma red: GO, executors con flash, tap, strobe, blinder, master y línea de comandos. Sin la clave del enlace no se puede controlar nada.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = remote.web.error { Text(error).foregroundStyle(.red) }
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
    }
}
