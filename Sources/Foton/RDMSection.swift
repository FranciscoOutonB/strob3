import FotonCore
import SwiftUI

/// Finds fixtures over RDM (through Art-Net nodes) and sets their DMX address remotely.
struct RDMSection: View {
    @Environment(ShowController.self) private var controller
    @State private var devices: [RDMDevice] = []
    @State private var busy = false
    @State private var status: String?
    @State private var identifying: Set<RDMUID> = []
    @State private var addresses: [RDMUID: Int] = [:]

    var body: some View {
        Section("RDM") {
            HStack {
                Button(busy ? "Buscando…" : "Buscar dispositivos RDM") { discover() }
                    .disabled(busy)
                Spacer()
                if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            }
            Text("Pide a los nodos Art-Net su tabla RDM en los universos del show y lee modelo, etiqueta y dirección de cada luminaria.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(devices) { d in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text([d.manufacturer, d.model].filter { !$0.isEmpty }.joined(separator: " ").nonEmpty ?? d.uid.description)
                            Text("\(d.uid.description) · nodo \(d.nodeIP) · universo \(controller.appUniverse(forPortAddress: d.portAddress))"
                                 + (d.label.isEmpty ? "" : " · «\(d.label)»")
                                 + (d.info.map { " · \($0.footprint) ch" } ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Identificar", isOn: Binding(get: { identifying.contains(d.uid) }, set: { identify(d, $0) }))
                            .toggleStyle(.button)
                            .controlSize(.small)
                    }
                    HStack {
                        Text("Dirección")
                        TextField("", value: Binding(get: { addresses[d.uid] ?? d.info?.startAddress ?? 1 },
                                                     set: { addresses[d.uid] = $0 }), format: .number)
                            .frame(width: 56)
                        Button("Asignar") { setAddress(d) }
                            .controlSize(.small)
                            .disabled(busy || addresses[d.uid] == nil || addresses[d.uid] == d.info?.startAddress)
                    }
                }
            }
        }
    }

    private var portAddresses: [Int] {
        let universes = Set(controller.show.fixtures.map(\.universe)).union(controller.show.output.routes.map(\.universe))
        return universes.sorted().map { $0 - 1 + controller.show.output.artNetOffset }
    }

    private var broadcast: (interface: String?, address: String) {
        let output = controller.show.output
        let iface = output.interface.flatMap { name in NetworkInterface.list().first { $0.name == name } }
        return (output.interface, iface?.broadcast ?? (output.host.hasSuffix(".255") ? output.host : "255.255.255.255"))
    }

    private func discover() {
        busy = true
        status = nil
        let (interface, address) = broadcast
        let ports = portAddresses.isEmpty ? [controller.show.output.artNetOffset] : portAddresses
        Task.detached {
            guard let client = ArtRDMClient(interface: interface) else { return }
            let found = client.discover(broadcast: address, portAddresses: ports).map { client.describe($0) }
            await MainActor.run {
                devices = found
                addresses = [:]
                busy = false
                status = found.isEmpty ? "Ningún dispositivo respondió" : "\(found.count) dispositivos"
            }
        }
    }

    private func setAddress(_ d: RDMDevice) {
        guard let address = addresses[d.uid], (1...512).contains(address) else { return }
        busy = true
        let interface = broadcast.interface
        Task.detached {
            let client = ArtRDMClient(interface: interface)
            let ok = client?.setStartAddress(d, address) == true
            let updated = ok ? client?.describe(d) : nil
            await MainActor.run {
                busy = false
                status = ok ? "Dirección \(address) asignada" : "El dispositivo no confirmó el cambio"
                if let updated, let i = devices.firstIndex(where: { $0.uid == d.uid }) {
                    devices[i] = updated
                    addresses[d.uid] = nil
                }
            }
        }
    }

    private func identify(_ d: RDMDevice, _ on: Bool) {
        if on { identifying.insert(d.uid) } else { identifying.remove(d.uid) }
        let interface = broadcast.interface
        Task.detached {
            _ = ArtRDMClient(interface: interface)?.identify(d, on)
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
