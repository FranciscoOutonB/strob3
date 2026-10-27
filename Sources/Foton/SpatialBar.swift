import FotonCore
import SwiftUI

/// Bottom bar: spatial target, target effects and masters.
struct SpatialBar: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        @Bindable var controller = controller
        VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 16) {
            Label("Objetivo", systemImage: "scope").foregroundStyle(.orange).fixedSize()
            axis("X", \.x)
            axis("Y", \.y)
            axis("Z", \.z)
            Button("Apuntar selección") { controller.aimSelected(at: controller.show.target) }
            Button("Seguir") { controller.updateSelected { $0.followsTarget = true } }
                .help("Las luminarias seleccionadas siguen el objetivo continuamente")
            Spacer()
        }
        HStack(spacing: 16) {
            Picker("Efecto", selection: $controller.show.effect) {
                ForEach(TargetEffect.allCases, id: \.self) { Text($0.rawValue) }
            }
            .fixedSize()
            .onChange(of: controller.show.effect) { _, new in
                if new == .none { controller.show.target = controller.effectCenter }
            }
            if controller.show.effect != .none {
                HStack(spacing: 6) {
                    Text("Radio").fixedSize()
                    Slider(value: $controller.show.effectRadius, in: 0.2...8).frame(width: 80)
                }
                HStack(spacing: 6) {
                    Text("Vel.").fixedSize()
                    Slider(value: $controller.show.effectSpeed, in: 0.01...1.5).frame(width: 80)
                }
            }

            Spacer()

            HStack(spacing: 6) {
                Text("Master").fixedSize()
                Slider(value: $controller.grandMaster, in: 0...1).frame(width: 100)
            }
            Toggle("Blackout", isOn: $controller.blackout)
                .toggleStyle(.button)
                .tint(.red)
        }
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func axis(_ label: String, _ key: WritableKeyPath<Vec3, Double>) -> some View {
        let binding = Binding<Double>(
            get: { controller.effectCenter[keyPath: key] },
            set: { value in
                var t = controller.effectCenter
                t[keyPath: key] = value
                controller.setTarget(t)
            }
        )
        return HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            TextField(label, value: binding, format: .number.precision(.fractionLength(1)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 52)
            if key == \Vec3.y {
                Stepper("", value: binding, step: 0.25).labelsHidden()
            }
        }
    }
}

struct DMXMonitorView: View {
    @Environment(ShowController.self) private var controller
    @State private var universe = 1

    var body: some View {
        let universes = Set(controller.show.fixtures.map(\.universe)).sorted()
        let frame = controller.frames[universe] ?? [UInt8](repeating: 0, count: 512)
        let owners = ownerMap()
        VStack(alignment: .leading) {
            Picker("Universo", selection: $universe) {
                ForEach(universes.isEmpty ? [1] : universes, id: \.self) { Text("Universo \($0)").tag($0) }
            }
            .frame(width: 200)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(38), spacing: 2), count: 24), spacing: 2) {
                    ForEach(0..<512, id: \.self) { i in
                        let value = frame[i]
                        VStack(spacing: 0) {
                            Text("\(i + 1)").font(.system(size: 8)).foregroundStyle(.secondary)
                            Text("\(value)").font(.system(size: 11, design: .monospaced))
                        }
                        .frame(width: 38, height: 30)
                        .background(Color.accentColor.opacity(Double(value) / 255 * 0.7))
                        .background(owners[i + 1] != nil ? Color.secondary.opacity(0.12) : .clear)
                        .help(owners[i + 1] ?? "Libre")
                    }
                }
            }
        }
        .padding()
    }

    private func ownerMap() -> [Int: String] {
        var map: [Int: String] = [:]
        for f in controller.show.fixtures where f.universe == universe {
            for (i, ch) in f.mode.channels.enumerated() where f.address + i <= 512 {
                map[f.address + i] = "\(f.name): \(ch.name)"
            }
        }
        return map
    }
}
