import FotonCore
import SwiftUI
import UniformTypeIdentifiers

/// A number field with a label and unit.
struct NumberRow: View {
    let title: String
    @Binding var value: Double
    var unit = "m"

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField("", value: $value, format: .number.precision(.fractionLength(0...2)))
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                Text(unit).foregroundStyle(.secondary).frame(width: 18, alignment: .leading)
            }
        }
    }
}

/// The room: size, reference and zones (stage, audience, booth, bar, trusses…).
struct VenueEditor: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        let venue = controller.show.venue
        Form {
            Section("Lugar") {
                TextField("Nombre", text: binding(\.name))
                NumberRow(title: "Ancho (X)", value: binding(\.width))
                NumberRow(title: "Fondo (Z)", value: binding(\.depth))
                NumberRow(title: "Altura / techo", value: binding(\.height))
                NumberRow(title: "Centro X", value: binding(\.centerX))
                NumberRow(title: "Centro Z", value: binding(\.centerZ))
                Menu("Empezar desde una plantilla") {
                    ForEach(Venue.templates, id: \.name) { t in
                        Button(t.name) { controller.updateVenue { $0 = t.venue } }
                    }
                }
                Text("El origen (0, 0) es el punto de referencia del lugar; por defecto el centro del escenario. Z crece hacia el público.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Modelos 3D") {
                ForEach(venue.models) { model in
                    ModelRow(model: model)
                }
                Button("Añadir modelo (OBJ, USDZ, DAE, SCN)…") { addModel() }
                Text("Se ven en el 3D. Si el modelo está en milímetros usa escala 0.001; en centímetros, 0.01. El archivo no se copia al show.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Zonas") {
                ForEach(venue.areas) { area in
                    AreaRow(area: area)
                }
                Menu("Añadir zona") {
                    ForEach(VenueAreaKind.allCases, id: \.self) { kind in
                        Button(kind.label) {
                            controller.updateVenue { v in
                                v.areas.append(VenueArea(name: kind.label, kind: kind, x: v.centerX, z: v.centerZ,
                                                         width: kind == .structure ? 10 : 6, depth: kind == .structure ? 0.3 : 4,
                                                         elevation: kind == .structure ? 6 : 0))
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func binding<T>(_ key: WritableKeyPath<Venue, T>) -> Binding<T> {
        Binding(get: { controller.show.venue[keyPath: key] }, set: { v in controller.updateVenue { $0[keyPath: key] = v } })
    }

    private func addModel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["obj", "usdz", "usd", "dae", "scn", "abc", "ply", "stl"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "Un modelo 3D del lugar, escenario o escenografía"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        controller.updateVenue { $0.models.append(VenueModel(name: url.deletingPathExtension().lastPathComponent, path: url.path)) }
    }
}

private struct ModelRow: View {
    @Environment(ShowController.self) private var controller
    let model: VenueModel

    var body: some View {
        DisclosureGroup {
            NumberRow(title: "X", value: binding(\.position.x))
            NumberRow(title: "Altura (Y)", value: binding(\.position.y))
            NumberRow(title: "Z", value: binding(\.position.z))
            NumberRow(title: "Giro", value: binding(\.rotation.y), unit: "°")
            NumberRow(title: "Inclinación X", value: binding(\.rotation.x), unit: "°")
            NumberRow(title: "Escala", value: binding(\.scale), unit: "×")
            HStack {
                Text(model.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Quitar", role: .destructive) { controller.updateVenue { $0.models.removeAll { $0.id == model.id } } }
            }
        } label: {
            Label(model.name, systemImage: FileManager.default.fileExists(atPath: model.path) ? "cube" : "exclamationmark.triangle")
        }
    }

    private func binding<T>(_ key: WritableKeyPath<VenueModel, T>) -> Binding<T> {
        Binding(get: { controller.show.venue.models.first { $0.id == model.id }?[keyPath: key] ?? model[keyPath: key] },
                set: { v in controller.updateVenue { venue in
                    if let i = venue.models.firstIndex(where: { $0.id == model.id }) { venue.models[i][keyPath: key] = v }
                } })
    }
}

private struct AreaRow: View {
    @Environment(ShowController.self) private var controller
    let area: VenueArea

    var body: some View {
        DisclosureGroup {
            TextField("Nombre", text: binding(\.name))
            Picker("Tipo", selection: binding(\.kind)) {
                ForEach(VenueAreaKind.allCases, id: \.self) { Text($0.label) }
            }
            Picker("Forma", selection: binding(\.shape)) {
                Text("Rectángulo").tag(VenueArea.Shape.rectangle)
                Text("Círculo / elipse").tag(VenueArea.Shape.ellipse)
            }
            .pickerStyle(.segmented)
            NumberRow(title: "Centro X", value: binding(\.x))
            NumberRow(title: "Centro Z", value: binding(\.z))
            NumberRow(title: area.shape == .ellipse ? "Diámetro X" : "Ancho", value: binding(\.width))
            NumberRow(title: area.shape == .ellipse ? "Diámetro Z" : "Fondo", value: binding(\.depth))
            NumberRow(title: "Rotación", value: binding(\.rotation), unit: "°")
            NumberRow(title: area.kind == .structure ? "Altura de colgado" : "Altura (tarima)", value: binding(\.elevation))
            Button("Eliminar zona", role: .destructive) {
                controller.updateVenue { $0.areas.removeAll { $0.id == area.id } }
            }
        } label: {
            HStack {
                let (r, g, b) = area.kind.rgb
                Circle().fill(Color(red: r, green: g, blue: b)).frame(width: 9, height: 9)
                Text(area.name)
                Spacer()
                Text(String(format: "%.1f × %.1f m", area.width, area.depth)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func binding<T>(_ key: WritableKeyPath<VenueArea, T>) -> Binding<T> {
        Binding(get: { controller.show.venue.areas.first { $0.id == area.id }?[keyPath: key] ?? area[keyPath: key] },
                set: { v in controller.updateArea(area.id) { $0[keyPath: key] = v } })
    }
}

/// Lays out the selection (circle, arc, line, grid), sets how it's mounted, and aligns / distributes / mirrors.
struct ArrangePanel: View {
    @Environment(ShowController.self) private var controller
    @State private var layout = ArrayLayout()
    @AppStorage("arrangeLive") private var live = true
    @State private var height = 6.0

    var body: some View {
        let count = controller.selection.count
        Form {
            Section {
                Text(count == 0 ? "Selecciona luminarias en la planta, el patch o un grupo."
                     : "\(count) luminarias, en el orden en que las seleccionaste (la 1 va primero).")
                    .font(.caption).foregroundStyle(count == 0 ? .orange : .secondary)
            }
            Section("Array") {
                Picker("Forma", selection: $layout.shape) {
                    ForEach(ArrayShape.allCases, id: \.self) { Text($0.label) }
                }
                .pickerStyle(.segmented)
                NumberRow(title: "Centro X", value: $layout.center.x)
                NumberRow(title: "Centro Z", value: $layout.center.z)
                NumberRow(title: "Altura", value: $layout.center.y)
                switch layout.shape {
                case .circle, .arc:
                    NumberRow(title: "Radio", value: $layout.radius)
                    NumberRow(title: "Ángulo inicial", value: $layout.startAngle, unit: "°")
                    if layout.shape == .arc { NumberRow(title: "Apertura", value: $layout.sweep, unit: "°") }
                    Toggle("Sentido horario", isOn: $layout.clockwise)
                    Picker("Orientación", selection: $layout.facing) {
                        ForEach(ArrayFacing.allCases, id: \.self) { Text($0.label) }
                    }
                    if layout.facing == .fixed { NumberRow(title: "Giro", value: $layout.yaw, unit: "°") }
                case .line:
                    NumberRow(title: "Separación", value: $layout.spacing)
                    NumberRow(title: "Dirección", value: $layout.lineAngle, unit: "°")
                    NumberRow(title: "Giro", value: $layout.yaw, unit: "°")
                case .grid:
                    NumberRow(title: "Separación", value: $layout.spacing)
                    Stepper("Columnas: \(layout.columns)", value: $layout.columns, in: 1...64)
                    NumberRow(title: "Giro", value: $layout.yaw, unit: "°")
                }
                NumberRow(title: "Ajuste de giro", value: $layout.yawOffset, unit: "°")
                if layout.shape == .circle, count > 0 {
                    let circumference = 2 * Double.pi * layout.radius
                    Text(String(format: "Separación entre luminarias: %.2f m (perímetro %.1f m)", circumference / Double(count), circumference))
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Toggle("En vivo", isOn: $live).help("Aplica cada cambio al momento")
                    Spacer()
                    Button("Centrar en la selección") { centerOnSelection() }
                    Button("Aplicar") { controller.arrangeSelected(layout) }
                        .buttonStyle(.borderedProminent)
                        .disabled(count == 0)
                }
            }
            Section("Montaje") {
                HStack {
                    Button("Colgada") { mount(pitch: 0, roll: 0) }
                    Button("En piso") { mount(pitch: 0, roll: 180) }
                    Button("De frente (horizontal)") { mount(pitch: -90, roll: 0) }
                }
                .disabled(count == 0)
                Text("Cambia cómo está montada sin tocar su giro: colgada (haz hacia abajo), en piso (hacia arriba) o de frente (haz hacia donde mira).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Ajustar selección") {
                HStack {
                    Text("Girar")
                    Button("−90°") { controller.rotateSelected(by: -90, asGroup: false) }
                    Button("−15°") { controller.rotateSelected(by: -15, asGroup: false) }
                    Button("+15°") { controller.rotateSelected(by: 15, asGroup: false) }
                    Button("+90°") { controller.rotateSelected(by: 90, asGroup: false) }
                }
                HStack {
                    Text("Alinear")
                    Button("X") { controller.alignSelected(.x) }
                    Button("Z") { controller.alignSelected(.z) }
                    Button("Altura") { controller.alignSelected(.height) }
                    Spacer()
                    Text("Distribuir")
                    Button("X") { controller.distributeSelected(.x) }
                    Button("Z") { controller.distributeSelected(.z) }
                }
                HStack {
                    Text("Espejo")
                    Button("Izquierda ↔ derecha") { controller.mirrorSelected(.x) }
                    Button("Frente ↔ fondo") { controller.mirrorSelected(.z) }
                }
                HStack {
                    NumberRow(title: "Altura", value: $height)
                    Button("Poner") { controller.updateSelected { $0.position.y = height } }
                }
            }
            .disabled(count == 0)
        }
        .formStyle(.grouped)
        .controlSize(.small)
        .onAppear { centerOnSelection() }
        .onChange(of: layout) { _, new in
            if live, count > 0 { controller.arrangeSelected(new) }
        }
    }

    /// Starts the array where the selection already is.
    private func centerOnSelection() {
        let fixtures = controller.selectedFixtures
        guard !fixtures.isEmpty else { return }
        let n = Double(fixtures.count)
        let liveBefore = live
        live = false
        layout.center = Vec3(fixtures.map(\.position.x).reduce(0, +) / n, fixtures.map(\.position.y).reduce(0, +) / n,
                             fixtures.map(\.position.z).reduce(0, +) / n)
        height = layout.center.y
        DispatchQueue.main.async { live = liveBefore }
    }

    private func mount(pitch: Double, roll: Double) {
        controller.updateSelected { f in
            f.rotation.x = pitch
            f.rotation.z = roll
        }
    }
}
