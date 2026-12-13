import FotonCore
import SwiftUI

/// Follow effects: several groups of heads following, avoiding or opening like a flower around markers.
struct FollowPanel: View {
    @Environment(ShowController.self) private var controller

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Seguimientos").font(.headline)
                Text("Grupos de cabezas que siguen, evitan o se abren alrededor de un marcador. Puede haber varios a la vez.")
                    .font(.caption).foregroundStyle(.secondary)
                Menu {
                    ForEach(FollowMode.allCases, id: \.self) { mode in
                        Button(mode.rawValue) { controller.addFollowEffect(mode) }
                    }
                } label: {
                    Label("Nuevo", systemImage: "plus")
                }
                .fixedSize()
                .disabled(controller.selection.isEmpty)
                .help("Con la selección (en su orden) y el marcador activo")
                Button("Parar todo") {
                    for e in controller.show.follows { controller.updateFollowEffect(e.id) { $0.running = false } }
                }
                .disabled(!controller.show.follows.contains(where: \.running))
                Spacer(minLength: 0)
            }
            .frame(width: 190, alignment: .leading)
            .padding(12)
            Divider()
            if controller.show.follows.isEmpty {
                ContentUnavailableView("Sin seguimientos", systemImage: "scope",
                                       description: Text("Selecciona cabezas y crea uno: Seguir, Evitar el punto o abrirse en Flor."))
                    .frame(maxWidth: .infinity)
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(controller.show.follows) { FollowCard(effect: $0).frame(width: 270) }
                    }
                    .padding(10)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(minHeight: 150, idealHeight: InspectorView.height, maxHeight: .infinity)
        .background(.background)
    }
}

private struct FollowCard: View {
    @Environment(ShowController.self) private var controller
    let effect: FollowEffect

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                TextField("Nombre", text: bind(\.name)).textFieldStyle(.plain).font(.headline)
                Toggle("", isOn: bind(\.running)).toggleStyle(.switch).labelsHidden()
                    .help(effect.running ? "Detener" : "Arrancar")
            }
            Picker("", selection: bind(\.mode)) {
                ForEach(FollowMode.allCases, id: \.self) { Text($0.rawValue) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            Picker("Marcador", selection: bind(\.marker)) {
                ForEach(controller.show.markers) { Text($0.name).tag($0.id) }
            }
            if effect.mode != .follow {
                row("Radio", value: bind(\.radius), in: 0...10, text: String(format: "%.1f m", effect.radius))
                row("Apertura", value: bind(\.opening), in: 0...1, text: "\(Int(effect.opening * 100)) %")
                row("Giro", value: bind(\.rotation), in: 0...360, text: "\(Int(effect.rotation))°")
                row("Rotar", value: bind(\.spin), in: -1...1, text: String(format: "%.2f v/s", effect.spin))
                Toggle("Por celda", isOn: bind(\.perCell))
                    .help("Cada subfixture apunta por su cuenta (pétalos por celda en barras con tilt por celda)")
            }
            FollowPreview(effect: effect)
            HStack {
                Button("Usar selección") {
                    let ids = controller.selectedFixtures.filter(\.profile.isMovingHead).map(\.id)
                    controller.updateFollowEffect(effect.id) { $0.fixtureIDs = ids }
                }
                .disabled(controller.selection.isEmpty)
                Button("Seleccionar") { controller.selection = Set(effect.fixtureIDs) }
                OrderMenu(action: { controller.orderFollowEffect(effect.id, $0) }) { Text("Orden") }
                    .fixedSize()
                    .help("El orden define dónde cae cada pétalo de la flor")
                Spacer()
                Button(role: .destructive) { controller.deleteFollowEffect(effect.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
            }
            Text("\(effect.fixtureIDs.count) luminarias").font(.caption).foregroundStyle(.secondary)
        }
        .controlSize(.small)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(effect.running ? 0.9 : 0.4)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(effect.running ? Color.green.opacity(0.7) : .clear, lineWidth: 1.5))
    }

    private func bind<T>(_ key: WritableKeyPath<FollowEffect, T>) -> Binding<T> {
        Binding(get: { (controller.show.follows.first { $0.id == effect.id } ?? effect)[keyPath: key] },
                set: { v in controller.updateFollowEffect(effect.id) { $0[keyPath: key] = v } })
    }

    private func row(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>, text: String) -> some View {
        HStack {
            Text(label).frame(width: 64, alignment: .leading)
            Slider(value: value, in: range)
            Text(text).font(.caption.monospacedDigit()).frame(width: 58, alignment: .trailing)
        }
    }
}

/// Top view of where the beams land around the marker (one dot per member).
private struct FollowPreview: View {
    let effect: FollowEffect

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !effect.running || effect.spin == 0)) { context in
            Canvas { ctx, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let scale = (min(size.width, size.height) / 2 - 6) / max(effect.radius, 0.5)
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(.secondary))
                let count = max(effect.fixtureIDs.count, 1)
                let t = context.date.timeIntervalSinceReferenceDate
                for n in 0..<count {
                    // Avoid depends on where each head hangs; the preview fans them out like a flower.
                    var shown = effect
                    if shown.mode == .avoid { shown.mode = .flower }
                    let p = shown.target(center: .zero, from: .zero, index: n, count: count, time: t)
                    let point = CGPoint(x: c.x + p.x * scale, y: c.y + p.z * scale)
                    let dot = Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
                    ctx.fill(dot, with: .color(effect.running ? .orange : .secondary))
                }
            }
        }
        .frame(height: 60)
    }
}
