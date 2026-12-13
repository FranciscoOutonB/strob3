import FotonCore
import SwiftUI

struct PatchSidebar: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        @Bindable var controller = controller
        let conflicts = controller.show.addressConflicts()
        let programmer = controller.programmer
        VStack(spacing: 0) {
        GroupPool()
        Divider()
        List(selection: $controller.selection) {
            Section("Patch") {
                ForEach(Array(controller.show.fixtures.enumerated()), id: \.element.id) { number, f in
                    HStack {
                        Text("\(f.number)")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                            .frame(width: 18, alignment: .trailing)
                            .help("Número para la línea de comandos")
                        Image(systemName: f.profile.isMovingHead ? "light.cylindrical.ceiling" : "light.recessed")
                            .foregroundStyle(f.followsTarget ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(f.name)
                            Text("\(f.profile.name) · \(f.mode.name)")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if programmer.entries[f.id] != nil {
                            Circle().fill(.orange).frame(width: 6, height: 6).help("Tiene valores en el programmer")
                        }
                        if let n = controller.selectionOrder.firstIndex(of: f.id), controller.selectionOrder.count > 1 {
                            Text("\(n + 1)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                .help("Orden de selección")
                        }
                        if f.linkedTo != nil {
                            Image(systemName: "link").font(.caption2).foregroundStyle(Color.accentColor)
                                .help("Vinculada: copia a otra luminaria")
                        }
                        Text(f.isPatched ? "\(f.universe).\(f.address)" + (f.extraPatches.isEmpty ? "" : " +\(f.extraPatches.count)") : "virtual")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(conflicts.contains(f.id) ? .red : (f.isPatched ? .secondary : .orange))
                            .help(conflicts.contains(f.id) ? "Direcciones solapadas con otra luminaria"
                                  : (f.isPatched ? "Universo.dirección" + (f.extraPatches.isEmpty ? "" : " (+ multipatch)") : "Sin patch: está en el diseño pero no sale por DMX"))
                    }
                    .tag(f.id)
                    .draggable(f.id.uuidString)
                }
                .onDelete { controller.show.fixtures.remove(atOffsets: $0) }
            }
        }
        .overlay {
            if controller.show.fixtures.isEmpty {
                ContentUnavailableView {
                    Label("Sin luminarias", systemImage: "light.recessed")
                } description: {
                    Text("Añade luminarias de la librería, importa un GDTF o un MVR, o baja perfiles de Open Fixture Library.")
                } actions: {
                    Button("Añadir luminarias (⇧⌘N)") { controller.toggleDrawer(.addFixtures) }
                }
            }
        }
        .contextMenu(forSelectionType: UUID.self) { _ in
            Button("Seguir marcador activo") { controller.followSelected() }
            Button("Dejar de seguir") { controller.stopFollowingSelected() }
            Button("Duplicar") { controller.duplicateSelected() }
            Button("Cambiar tipo, clonar, vincular…") { controller.sideDrawer = .fixtureTools }
            Button("Quitar del patch (virtual)") { controller.unpatchSelected() }
            Divider()
            Button("Eliminar", role: .destructive) { controller.deleteSelected() }
        }
        .onDeleteCommand { controller.deleteSelected() }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { controller.toggleDrawer(.addFixtures) } label: { Label("Añadir", systemImage: "plus") }
                Button { controller.step(-1) } label: { Image(systemName: "chevron.left") }
                    .help("Anterior (⌘[)")
                Button { controller.step(1) } label: { Image(systemName: "chevron.right") }
                    .help("Siguiente (⌘])")
                Menu {
                    Button("Volver al conjunto (⌘\\)") { controller.selectStepSet() }
                    Button("Impares de la selección") { controller.selectAlternate(odd: true) }
                    Button("Pares de la selección") { controller.selectAlternate(odd: false) }
                    Button("Invertir selección") { controller.invertSelection() }
                    Button("Mismo tipo") { controller.selectSameType() }
                } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Herramientas de selección")
                Button { controller.importLibrary() } label: { Label("Librería", systemImage: "square.and.arrow.down") }
                    .help("Importar perfiles de Open Fixture Library")
                Spacer()
                Text("\(controller.show.fixtures.count)").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .padding(8)
            .background(.bar)
        }
    }
}

struct AddFixturePanel: View {
    @Environment(ShowController.self) private var controller
    @State private var search = ""
    @State private var profileID: String?
    @State private var modeIndex = 0
    @State private var count = 1
    @State private var universe = 1
    @State private var autoAddress = true
    @State private var address = 1
    @State private var spacing = 1.0
    @State private var height = 5.0

    private var profiles: [FixtureProfile] {
        let all = controller.allProfiles
        guard !search.isEmpty else { return all }
        return all.filter { "\($0.manufacturer) \($0.name)".localizedCaseInsensitiveContains(search) }
    }

    private var profile: FixtureProfile? { controller.allProfiles.first { $0.id == profileID } }

    var body: some View {
        VSplitView {
            VStack(spacing: 0) {
                TextField("Buscar", text: $search).textFieldStyle(.roundedBorder).padding(8)
                List(selection: $profileID) {
                    ForEach(Dictionary(grouping: profiles, by: \.manufacturer).sorted(by: { $0.key < $1.key }), id: \.key) { group in
                        Section(group.key) {
                            ForEach(group.value) { p in
                                Text(p.name).tag(p.id).contextMenu {
                                    Button("Exportar perfil…") { controller.exportProfile(p) }
                                }
                            }
                        }
                    }
                }
                HStack {
                    Button("Importar archivo…") { controller.importLibrary() }
                        .help("GDTF, Open Fixture Library (.json) o perfiles de STROB3")
                    Button("Buscar en OFL…") { controller.sideDrawer = .library }
                        .help("Busca y descarga perfiles de open-fixture-library.org")
                }
                .padding(8)
            }
            .frame(minHeight: 180)

            Form {
                if let profile {
                    Section(profile.name) {
                        Picker("Modo", selection: $modeIndex) {
                            ForEach(profile.modes.indices, id: \.self) { i in
                                Text("\(profile.modes[i].name) (\(profile.modes[i].channels.count) ch)").tag(i)
                            }
                        }
                        LabeledContent("Pan / Tilt", value: profile.isMovingHead ? "\(Int(profile.panRange))° / \(Int(profile.tiltRange))°" : "Fija")
                    }
                    Section("Patch") {
                        Stepper("Cantidad: \(count)", value: $count, in: 1...64)
                        Stepper("Universo: \(universe)", value: $universe, in: 1...32768)
                        Toggle("Dirección automática", isOn: $autoAddress)
                        if !autoAddress {
                            Stepper("Dirección inicial: \(address)", value: $address, in: 1...512)
                        }
                    }
                    Section("Posición") {
                        LabeledContent("Separación (m)") { TextField("", value: $spacing, format: .number).frame(width: 60) }
                        LabeledContent("Altura (m)") { TextField("", value: $height, format: .number).frame(width: 60) }
                        Text("Altura < 0.5 m las coloca en el piso apuntando hacia arriba.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section {
                        Button {
                            controller.addFixtures(profile: profile, modeIndex: modeIndex, count: count, universe: universe,
                                                   startAddress: autoAddress ? nil : address, namePrefix: profile.name,
                                                   spacing: spacing, height: height)
                        } label: {
                            Label("Añadir \(count) al patch", systemImage: "plus.circle.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .help("El cajón queda abierto para seguir añadiendo")
                        Button {
                            controller.addFixtures(profile: profile, modeIndex: modeIndex, count: count, universe: universe,
                                                   startAddress: autoAddress ? nil : address, namePrefix: profile.name,
                                                   spacing: spacing, height: height)
                            controller.sideDrawer = .arrange
                        } label: {
                            Label("Añadir y disponer (círculo, arco…)", systemImage: "circle.dashed").frame(maxWidth: .infinity)
                        }
                        .help("Las añade seleccionadas y abre Disposición para colocarlas en círculo, arco, línea o grilla")
                        let footprint = profile.modes[safe: modeIndex]?.channels.count ?? 1
                        let universes = Int((Double(count * footprint) / 512).rounded(.up))
                        Text("\(count) × \(footprint) canales = \(count * footprint)" + (universes > 1 ? " · ocupa ~\(universes) universos (pasa al siguiente cuando no cabe)" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Elige un perfil de la librería").foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 260)
        }
        .onChange(of: profileID) { modeIndex = 0 }
    }
}

/// Stored groups as a button pool. Click selects in stored order, ⇧-click adds.
/// `large` is the workspace pane: bigger buttons to hit during a show.
struct GroupPool: View {
    @Environment(ShowController.self) private var controller
    var large = false
    @State private var renaming: FixtureGroup?
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Grupos").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if large {
                    Button("Deseleccionar") { controller.selection = [] }
                        .buttonStyle(.borderless)
                        .disabled(controller.selection.isEmpty)
                }
                Button { controller.storeGroup() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .disabled(controller.selection.isEmpty)
                    .help("Guardar la selección como grupo, en el orden en que la elegiste (⌥⌘G)")
            }
            if controller.show.groups.isEmpty {
                Text("Selecciona luminarias y pulsa + para guardar un grupo.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: large ? 110 : 72), spacing: large ? 6 : 4)], spacing: large ? 6 : 4) {
                ForEach(controller.show.groups) { group in
                    let selected = !group.fixtureIDs.isEmpty && Set(group.fixtureIDs) == controller.selection
                    Button {
                        controller.selectGroup(group.id, additive: NSEvent.modifierFlags.contains(.shift))
                    } label: {
                        VStack(spacing: 1) {
                            Text(group.name).lineLimit(large ? 2 : 1).font(large ? .body.weight(.medium) : nil)
                            Text("\(group.fixtureIDs.count)").font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: large ? 44 : nil)
                    }
                    .buttonStyle(.bordered)
                    .tint(selected ? .accentColor : nil)
                    .midiMappable(.group((controller.show.groups.firstIndex { $0.id == group.id } ?? 0) + 1))
                    .contextMenu {
                        Button("Renombrar…") {
                            newName = group.name
                            renaming = group
                        }
                        Button("Actualizar con la selección") { controller.updateGroup(group.id) }
                            .disabled(controller.selection.isEmpty)
                        OrderMenu(action: { controller.orderGroup(group.id, $0) }) { Text("Ordenar") }
                        Divider()
                        Button("Eliminar", role: .destructive) { controller.deleteGroup(group.id) }
                    }
                }
            }
        }
        .padding(8)
        .alert("Renombrar grupo", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nombre", text: $newName)
            Button("Guardar") {
                if let renaming { controller.renameGroup(renaming.id, to: newName) }
            }
            Button("Cancelar", role: .cancel) {}
        }
    }
}
