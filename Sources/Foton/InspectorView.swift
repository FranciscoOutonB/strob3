import AppKit
import FotonCore
import SwiftUI

struct InspectorView: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        let _ = controller.liveRevision
        let selected = controller.selectedFixtures
        if let first = selected.first {
            Form {
                header(first, count: selected.count)
                ControlsSection(first: first, selected: selected)
                if first.profile.isMovingHead { PositionSection(first: first) }
                RawChannelsSection(first: first)
                PlacementSection(first: first, single: selected.count == 1)
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView("Sin selección", systemImage: "lightbulb",
                                   description: Text("Selecciona luminarias en el patch o en la planta."))
        }
    }

    @ViewBuilder private func header(_ f: Fixture, count: Int) -> some View {
        Section {
            VStack(alignment: .leading) {
                Text(count == 1 ? f.name : "\(count) luminarias").font(.headline)
                Text("\(f.profile.manufacturer) \(f.profile.name) · \(f.mode.name)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Binding that reads the first selected fixture and writes to all of them.
@MainActor
private func selectedBinding<T>(_ controller: ShowController, _ first: Fixture,
                                get: @escaping (Fixture) -> T, set: @escaping (inout Fixture, T) -> Void) -> Binding<T> {
    Binding(
        get: { controller.show.fixtures.first { $0.id == first.id }.map(get) ?? get(first) },
        set: { value in controller.updateSelected { set(&$0, value) } }
    )
}

private struct ControlsSection: View {
    @Environment(ShowController.self) private var controller
    let first: Fixture
    let selected: [Fixture]

    var body: some View {
        let mode = first.mode
        Section("Luz") {
            slider(.intensity, "Intensidad")
            if mode.has(.red) || mode.has(.cyan) {
                ColorPicker("Color", selection: colorBinding, supportsOpacity: false)
            }
            ForEach([ChannelKind.white, .amber, .uv, .lime], id: \.self) { kind in
                if mode.has(kind) { slider(kind, kind.label) }
            }
            ForEach([ChannelKind.zoom, .focus, .iris], id: \.self) { kind in
                if mode.has(kind) { slider(kind, kind.label) }
            }
            HStack {
                Button("Full") { controller.updateSelected { $0.state[.intensity] = 1 } }
                Button("Off") { controller.updateSelected { $0.state[.intensity] = 0 } }
                Button("Blanco") { controller.updateSelected { for k in [ChannelKind.red, .green, .blue] { $0.state[k] = 1 } } }
            }
        }
    }

    private func slider(_ kind: ChannelKind, _ label: String) -> some View {
        let binding = selectedBinding(controller, first, get: { $0.state[kind] }, set: { $0.state[kind] = $1 })
        return LabeledContent(label) {
            HStack {
                Slider(value: binding, in: 0...1)
                Text("\(Int((binding.wrappedValue * 100).rounded()))%").monospacedDigit().frame(width: 40, alignment: .trailing)
            }
        }
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: {
                let s = controller.show.fixtures.first { $0.id == first.id }?.state ?? first.state
                return Color(red: s[.red], green: s[.green], blue: s[.blue])
            },
            set: { color in
                guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
                controller.updateSelected {
                    $0.state[.red] = c.redComponent
                    $0.state[.green] = c.greenComponent
                    $0.state[.blue] = c.blueComponent
                    // Subtractive mixing for CMY fixtures.
                    $0.state[.cyan] = 1 - c.redComponent
                    $0.state[.magenta] = 1 - c.greenComponent
                    $0.state[.yellow] = 1 - c.blueComponent
                }
            }
        )
    }
}

private struct PositionSection: View {
    @Environment(ShowController.self) private var controller
    let first: Fixture

    var body: some View {
        let p = first.profile
        Section("Pan / Tilt") {
            angle("Pan", range: p.panRange, get: { $0.state.pan }, set: { $0.state.pan = $1 })
            angle("Tilt", range: p.tiltRange, get: { $0.state.tilt }, set: { $0.state.tilt = $1 })
            Toggle("Seguir objetivo espacial", isOn: selectedBinding(controller, first, get: \.followsTarget, set: { $0.followsTarget = $1 }))
            HStack {
                Button("Apuntar al objetivo") { controller.aimSelected(at: controller.show.target) }
                Button("Home") { controller.updateSelected { $0.state.pan = 0; $0.state.tilt = 0; $0.followsTarget = false } }
            }
        }
    }

    private func angle(_ label: String, range: Double, get: @escaping (Fixture) -> Double, set: @escaping (inout Fixture, Double) -> Void) -> some View {
        let binding = selectedBinding(controller, first, get: get, set: { f, v in
            f.followsTarget = false
            set(&f, v)
        })
        return LabeledContent(label) {
            HStack {
                Slider(value: binding, in: -range / 2...max(range / 2, 0.001))
                Text("\(Int(binding.wrappedValue.rounded()))°").monospacedDigit().frame(width: 44, alignment: .trailing)
            }
        }
    }
}

private struct RawChannelsSection: View {
    @Environment(ShowController.self) private var controller
    let first: Fixture

    var body: some View {
        let channels = first.mode.channels.filter { !$0.kind.isContinuous && $0.fineLevel == 0 }
        if !channels.isEmpty {
            Section("Canales") {
                ForEach(channels, id: \.name) { channel in
                    let binding = selectedBinding(controller, first,
                                                  get: { Double($0.state.raw[channel.name] ?? channel.defaultValue) },
                                                  set: { $0.state.raw[channel.name] = Int($1.rounded()) })
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(channel.name)
                            Spacer()
                            if !channel.ranges.isEmpty {
                                Menu(currentLabel(channel, Int(binding.wrappedValue))) {
                                    ForEach(channel.ranges, id: \.self) { r in
                                        Button("\(r.label) (\(r.start)–\(r.end))") { binding.wrappedValue = Double(r.start) }
                                    }
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            }
                            Text("\(Int(binding.wrappedValue))").monospacedDigit().frame(width: 32, alignment: .trailing)
                        }
                        Slider(value: binding, in: 0...255, step: 1)
                    }
                }
            }
        }
    }

    private func currentLabel(_ channel: ChannelDefinition, _ value: Int) -> String {
        channel.ranges.first { value >= $0.start && value <= $0.end }?.label ?? "—"
    }
}

private struct PlacementSection: View {
    @Environment(ShowController.self) private var controller
    let first: Fixture
    let single: Bool

    var body: some View {
        Section("Patch y ubicación") {
            if single {
                TextField("Nombre", text: selectedBinding(controller, first, get: \.name, set: { $0.name = $1 }))
                Picker("Modo", selection: selectedBinding(controller, first, get: \.modeIndex, set: { $0.modeIndex = $1 })) {
                    ForEach(first.profile.modes.indices, id: \.self) { i in
                        Text("\(first.profile.modes[i].name) (\(first.profile.modes[i].channels.count) ch)").tag(i)
                    }
                }
                Stepper("Dirección: \(first.address)–\(first.lastAddress)",
                        value: selectedBinding(controller, first, get: \.address, set: { $0.address = $1 }), in: 1...512)
            }
            Stepper("Universo: \(first.universe)", value: selectedBinding(controller, first, get: \.universe, set: { $0.universe = $1 }), in: 1...32768)
            vector("Posición (m)", get: \.position, set: { $0.position = $1 })
            vector("Rotación (°)", get: \.rotation, set: { $0.rotation = $1 })
            HStack {
                Button("Colgada") { controller.updateSelected { $0.rotation = .zero } }
                Button("En piso") { controller.updateSelected { $0.rotation = Vec3(0, 0, 180) } }
            }
        }
    }

    /// Per-component bindings so editing X on a multi-selection doesn't overwrite everyone's Y/Z.
    private func vector(_ label: String, get: @escaping (Fixture) -> Vec3, set: @escaping (inout Fixture, Vec3) -> Void) -> some View {
        func component(_ axis: WritableKeyPath<Vec3, Double>) -> Binding<Double> {
            selectedBinding(controller, first, get: { get($0)[keyPath: axis] }, set: { f, v in
                var vec = get(f)
                vec[keyPath: axis] = v
                set(&f, vec)
            })
        }
        return LabeledContent(label) {
            HStack(spacing: 4) {
                TextField("X", value: component(\.x), format: .number.precision(.fractionLength(0...2)))
                TextField("Y", value: component(\.y), format: .number.precision(.fractionLength(0...2)))
                TextField("Z", value: component(\.z), format: .number.precision(.fractionLength(0...2)))
            }
            .textFieldStyle(.roundedBorder)
            .frame(width: 180)
        }
    }
}
