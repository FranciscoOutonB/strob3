import FotonCore
import SwiftUI
import UIKit

@main
struct FotonRemoteApp: App {
    @State private var link = FotonLink()
    @State private var host = ShowHost()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(link)
                .environment(host)
                .onAppear {
                    link.local = host
                    host.start()
                    link.start()
                    // A remote on stage must not dim or lock mid-show.
                    UIApplication.shared.isIdleTimerDisabled = true
                }
                .onChange(of: scenePhase) { _, phase in
                    // Back from the background: the socket may be dead, don't wait for the timeout.
                    if phase == .active { link.reconnect() }
                    // Ableton Link: active in the foreground only (LinkKit guidelines).
                    if phase == .active { host.abletonLink.setActive(true) }
                    if phase == .background { host.abletonLink.setActive(false) }
                }
                .onOpenURL { url in
                    // A show from Files, AirDrop or another app: open it and run it here.
                    host.open(url)
                    link.mode = .show
                }
        }
    }
}

struct ConnectionSettings: View {
    @Environment(FotonLink.self) private var link
    @Environment(ShowHost.self) private var host
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var exportDocument: ShowDocument?
    @AppStorage("uiScale") private var uiScale = 0.0

    var body: some View {
        @Bindable var link = link
        NavigationStack {
            Form {
                Section {
                    Picker("Modo", selection: $link.mode) {
                        ForEach(FotonLink.Mode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(link.mode == .show
                         ? "La iPad corre el show y manda el DMX ella sola; la Mac no hace falta."
                         : "La iPad controla STROB3 en la Mac por OSC.")
                }
                if link.mode == .show {
                    ShowSections(importing: $importing, exportDocument: $exportDocument)
                } else {
                    remoteSections
                }
                MIDISection()
                Section {
                    Picker("Tamaño de la interfaz", selection: $uiScale) {
                        Text("Automático").tag(0.0)
                        ForEach([0.65, 0.75, 0.85, 1.0], id: \.self) { v in
                            Text("\(Int(v * 100)) %").tag(v)
                        }
                    }
                } header: {
                    Text("Pantalla")
                } footer: {
                    Text("Automático ajusta botones y faders al tamaño del iPad: 100 % en un iPad de 13\" horizontal.")
                }
                Section {
                    NavigationLink("Acerca de STROB3") { AboutView() }
                }
            }
            .navigationTitle(link.mode == .show ? "Show" : "Conexión")
            .showFilePickers(host: host, importing: $importing, exportDocument: $exportDocument)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Listo") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var remoteSections: some View {
        @Bindable var link = link
                Section {
                    LabeledContent("Estado", value: stateText)
                    if !link.peer.isEmpty { LabeledContent("Conectado a", value: link.peer) }
                }
                Section {
                    Toggle("Dirección manual", isOn: $link.useManual)
                } footer: {
                    Text("Sin dirección manual, la iPad busca STROB3 en la red (Bonjour). En STROB3 de la Mac activa OSC en Ajustes → Control remoto.")
                }
                if link.useManual {
                    Section("Dirección de STROB3") {
                        TextField("IP de la Mac (ej. 192.168.1.20)", text: $link.manualHost)
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("Puerto OSC", value: $link.manualPort, format: .number.grouping(.never))
                            .keyboardType(.numberPad)
                        Button("Conectar") { link.reconnect() }
                    }
                } else {
                    Section("STROB3 en la red") {
                        if link.found.isEmpty {
                            HStack { ProgressView(); Text("Buscando…").foregroundStyle(.secondary) }
                        }
                        choice("Automático (el primero)", selected: link.preferredService == nil) { link.preferredService = nil }
                        ForEach(link.found, id: \.self) { name in
                            choice(name, selected: link.preferredService == name) { link.preferredService = name }
                        }
                    }
                }
                Section {
                    Button("Reconectar ahora") { link.reconnect() }
                }
                CopyShowSection()
    }

    private var stateText: String {
        switch link.phase {
        case .connected: "Conectado"
        case .connecting: "Conectando…"
        case .lost: "Sin respuesta, reintentando…"
        case .searching: "Buscando…"
        }
    }

    private func choice(_ title: String, selected: Bool, _ pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
    }
}

/// Remote mode: copy the show the Mac is running to this iPad in one tap, to run it here later.
struct CopyShowSection: View {
    @Environment(FotonLink.self) private var link
    @Environment(ShowHost.self) private var host

    var body: some View {
        let connected = link.phase == .connected
        let name = link.status.show.isEmpty ? "el show" : "«\(link.status.show)»"
        Section {
            Button {
                Task { await link.copyShowFromMac() }
            } label: {
                HStack {
                    Label("Copiar \(name) a la iPad", systemImage: "square.and.arrow.down.on.square")
                    if link.copyingShow { Spacer(); ProgressView() }
                }
            }
            .disabled(!connected || link.copyingShow)
            if connected, link.status.webPort == 0 {
                Text("En STROB3 de la Mac: Ajustes → Control remoto → enciende el control web.")
                    .font(.footnote).foregroundStyle(.orange)
            }
            if let message = host.message, link.copyingShow || link.copiedShow != nil || message.hasPrefix("No") || message.hasPrefix("STROB3") {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            if let copied = link.copiedShow {
                Button("Correr «\(copied)» en esta iPad") { link.mode = .show }
            }
        } header: {
            Text("Copiar el show a la iPad")
        } footer: {
            Text("Descarga el show completo de la Mac (patch, cues, executors, phasers, patrones, audio) y lo guarda en la iPad para correrlo sin la Mac. La Mac sigue mandando DMX: si lo corres aquí, apaga la salida de la Mac para no mandar dos veces.")
        }
    }
}
