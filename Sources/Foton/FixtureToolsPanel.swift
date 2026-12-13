import FotonCore
import SwiftUI

/// Adds one more DMX address that outputs the same channels (multipatch).
struct MultipatchAdder: View {
    @Environment(ShowController.self) private var controller
    let fixture: Fixture
    @State private var universe = 1
    @State private var address = 1

    var body: some View {
        HStack {
            Text("+ salida")
            TextField("U", value: $universe, format: .number.grouping(.never)).frame(width: 44)
            Text(".")
            TextField("Dir", value: $address, format: .number.grouping(.never)).frame(width: 50)
            Button("Añadir") { controller.addExtraPatch(fixture.id, universe: max(universe, 1), address: min(max(address, 1), 512)) }
        }
        .help("Multipatch: la misma luminaria sale también por esta dirección (p. ej. dos equipos iguales que hacen lo mismo)")
    }
}

/// grandMA-style fixture tools: change type, clone programming, link output fixtures to design ones, virtual patch.
struct FixtureToolsPanel: View {
    @Environment(ShowController.self) private var controller
    @State private var search = ""
    @State private var profileID: String?
    @State private var modeIndex = 0
    @State private var repatch = true
    @State private var sources: [UUID] = []
    @State private var targets: [UUID] = []
    @State private var options = CloneOptions()
    @State private var leaders: [UUID] = []
    @State private var message: String?

    private var profiles: [FixtureProfile] {
        let all = controller.allProfiles
        guard !search.isEmpty else { return all }
        return all.filter { "\($0.manufacturer) \($0.name)".localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        let count = controller.selection.count
        Form {
            Section {
                Text(count == 0 ? "Selecciona luminarias en el patch, la planta o con un grupo." : "\(count) luminarias seleccionadas.")
                    .font(.caption).foregroundStyle(count == 0 ? .orange : .secondary)
                if let message { Text(message).font(.caption).foregroundStyle(.green) }
            }
            typeSection(count)
            cloneSection
            linkSection(count)
            Section("Patch virtual") {
                Button("Quitar la selección del patch") {
                    controller.unpatchSelected()
                    message = "\(count) luminarias sin patch: siguen en el diseño y la programación"
                }
                .disabled(count == 0)
                Text("Una luminaria sin patch existe en la planta, el 3D, cues y presets, pero no sale por DMX. Útil para diseñar antes de tener el rig, o como «luminaria de diseño» a la que se vinculan las reales. Para que una luminaria salga por varias direcciones, usa Multipatch en el inspector (Faders → Patch y ubicación).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .controlSize(.small)
    }

    private func typeSection(_ count: Int) -> some View {
        Section("Cambiar tipo (perfil y modo)") {
            TextField("Buscar perfil", text: $search)
            Picker("Perfil", selection: $profileID) {
                Text("Elige…").tag(String?.none)
                ForEach(profiles) { p in Text("\(p.manufacturer) · \(p.name)").tag(Optional(p.id)) }
            }
            if let profile = controller.allProfiles.first(where: { $0.id == profileID }) {
                Picker("Modo", selection: $modeIndex) {
                    ForEach(profile.modes.indices, id: \.self) { i in
                        Text("\(profile.modes[i].name) (\(profile.modes[i].channels.count) ch)").tag(i)
                    }
                }
                Toggle("Re-patchear las que ya no caben (hacia adelante)", isOn: $repatch)
                Button("Cambiar \(count) luminarias a \(profile.name)") {
                    controller.replaceType(of: controller.selectionOrder, profile: profile, modeIndex: modeIndex, repatch: repatch)
                    message = "Tipo cambiado: se conservan posición, patch y programación (por función)"
                }
                .disabled(count == 0)
            }
            Text("Se conservan posición, rotación, número, patch, cues, presets y grupos. Los valores pasan por función (dimmer, color, pan/tilt…).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var cloneSection: some View {
        Section("Clonar programación") {
            HStack {
                Button("Origen: usar selección (\(controller.selection.count))") { sources = controller.selectionOrder }
                Spacer()
                Text(names(sources)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack {
                Button("Destino: usar selección (\(controller.selection.count))") { targets = controller.selectionOrder }
                Spacer()
                Text(names(targets)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Toggle("Cues", isOn: $options.cues)
            Toggle("Presets", isOn: $options.presets)
            Toggle("Grupos y phasers (añade el destino junto al origen)", isOn: Binding(
                get: { options.groups && options.phasers }, set: { options.groups = $0; options.phasers = $0 }))
            Toggle("Look por defecto", isOn: $options.defaultLook)
            Picker("Si el destino ya tiene datos", selection: $options.overwrite) {
                Text("Sobrescribir").tag(true)
                Text("Conservar los suyos").tag(false)
            }
            Button("Clonar \(sources.count) → \(targets.count)") {
                let changed = controller.cloneFixtures(from: sources, to: targets, options: options)
                message = "Clonado: \(changed) cues y presets actualizados"
            }
            .buttonStyle(.borderedProminent)
            .disabled(sources.isEmpty || targets.isEmpty)
            Text("Como Clone en MA: cada destino recibe lo del origen en la misma posición (si hay menos orígenes, se repiten). También en la línea de comandos: clone 1 thru 4 at 11 thru 14.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func linkSection(_ count: Int) -> some View {
        Section("Vincular salida a diseño") {
            HStack {
                Button("Luminarias de diseño: usar selección (\(controller.selection.count))") { leaders = controller.selectionOrder }
                Spacer()
                Text(names(leaders)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack {
                Button("Vincular la selección a ellas") {
                    controller.linkSelected(to: leaders)
                    message = "Vinculadas: copian en vivo a las de diseño"
                }
                .disabled(leaders.isEmpty || count == 0)
                Button("Desvincular la selección") { controller.unlinkSelected() }
                    .disabled(count == 0)
            }
            Text("Cada luminaria de salida copia en vivo a su luminaria de diseño (en orden), aunque sean de otro tipo: dimmer, color, pan/tilt (respetando invertir) y canales con el mismo nombre. Programa sobre las de diseño (pueden estar sin patch) y sale por las reales.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func names(_ ids: [UUID]) -> String {
        let byID = Dictionary(controller.show.fixtures.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let list = ids.compactMap { byID[$0] }.map { "\($0.number)" }
        return list.isEmpty ? "—" : list.prefix(8).joined(separator: ", ") + (list.count > 8 ? "…" : "")
    }
}
