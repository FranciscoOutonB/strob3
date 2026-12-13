import FotonCore
import SwiftUI

/// Buttons for a channel made of steps (color wheel, gobos, prism, shutter, macros…) instead of a fader.
/// Gobos show their pattern, colors a swatch; a step that spans a range (e.g. strobe slow→fast) also gets
/// a slider inside that range.
struct StepPicker: View {
    let channel: ChannelDefinition
    @Binding var dmx: Int
    var programmed = false

    private static let openWords = ["open", "abierto", "white", "blanco", "no gobo"]

    /// The profile's ranges; a gobo wheel without them gets steps of 16 (what the 3D view assumes too).
    static func steps(for channel: ChannelDefinition) -> [ChannelRange] {
        if !channel.ranges.isEmpty { return channel.ranges }
        guard channel.kind == .gobo else { return [] }
        return [ChannelRange(start: 0, end: 15, label: "Abierto")]
            + (1...7).map { ChannelRange(start: $0 * 16, end: $0 * 16 + 15, label: "Gobo \($0)") }
    }

    static func usesSteps(_ channel: ChannelDefinition) -> Bool { !steps(for: channel).isEmpty }

    var body: some View {
        let steps = Self.steps(for: channel)
        let current = steps.first { dmx >= $0.start && dmx <= $0.end }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(current?.label ?? "—").font(.caption2).lineLimit(1)
                Spacer()
                Text("\(dmx)").font(.caption.monospacedDigit()).foregroundStyle(programmed ? Color.orange : .secondary)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.fixed(58), spacing: 4), GridItem(.fixed(58), spacing: 4)], spacing: 4) {
                    ForEach(steps, id: \.self) { step in
                        button(step, selected: step == current, steps: steps)
                    }
                }
            }
            if let current, current.end - current.start >= 16, channel.kind != .gobo {
                // Inside a wide step: how far (strobe speed, rotation…).
                Slider(value: Binding(get: { Double(dmx) },
                                      set: { dmx = Int($0.rounded()) }),
                       in: Double(current.start)...Double(current.end))
                    .controlSize(.mini)
                    .help("\(current.label): \(current.start)–\(current.end)")
            }
            if channel.ranges.isEmpty {
                Text("Pasos genéricos de 16").font(.caption2).foregroundStyle(.secondary)
                    .help("El perfil no trae los rangos de esta rueda; ajusta si no coinciden con tus gobos")
            }
        }
        .frame(width: 124)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func button(_ step: ChannelRange, selected: Bool, steps: [ChannelRange]) -> some View {
        Button { dmx = step.start } label: {
            VStack(spacing: 2) {
                icon(step, steps: steps).frame(width: 26, height: 26)
                Text(step.label).font(.system(size: 9)).lineLimit(2).multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
            }
            .frame(width: 54, height: 50)
            .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.1)))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(selected ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(step.label) (\(step.start)–\(step.end))")
    }

    @ViewBuilder
    private func icon(_ step: ChannelRange, steps: [ChannelRange]) -> some View {
        let label = step.label.lowercased()
        let isOpen = Self.openWords.contains(where: label.contains)
        switch channel.kind {
        case .gobo:
            if isOpen {
                Circle().fill(Color.white.opacity(0.9)).overlay(Circle().stroke(.secondary))
            } else {
                // Same numbering as Fixture.goboIndex, so the button matches the 3D projection.
                let gobos = steps.filter { r in !Self.openWords.contains(where: r.label.lowercased().contains) }
                let index = (gobos.firstIndex(of: step) ?? 0) + 1
                Image(nsImage: Gobo.image(index)).resizable().clipShape(Circle())
                    .overlay(Circle().stroke(.secondary))
            }
        case .colorWheel:
            if let rgb = step.displayColor {
                Circle().fill(Color(rgb: rgb)).overlay(Circle().stroke(.secondary))
            } else if let color = Self.swatch(label) {
                Circle().fill(color).overlay(Circle().stroke(.secondary))
            } else {
                Image(systemName: "circle.lefthalf.filled").font(.title3).foregroundStyle(.secondary)
            }
        default:
            Image(systemName: Self.symbol(channel.kind, label)).font(.body).foregroundStyle(.secondary)
        }
    }

    /// A color for wheel steps named after one ("Rojo", "Deep blue", "CTO"…).
    static func swatch(_ label: String) -> Color? {
        let table: [([String], Color)] = [
            (["blanco", "white", "open", "abierto"], .white),
            (["rojo", "red"], .red), (["naranja", "orange"], .orange), (["ámbar", "amber", "cto"], Color(red: 1, green: 0.7, blue: 0.3)),
            (["amarillo", "yellow"], .yellow), (["lima", "lime"], Color(red: 0.7, green: 1, blue: 0.2)),
            (["verde", "green"], .green), (["cian", "cyan", "turquesa"], .cyan), (["azul", "blue", "ctb"], .blue),
            (["magenta"], Color(red: 1, green: 0, blue: 0.8)), (["rosa", "pink"], .pink),
            (["morado", "violeta", "purple", "lavanda", "lavender", "uv"], .purple),
        ]
        return table.first { words, _ in words.contains(where: label.contains) }?.1
    }

    private static func symbol(_ kind: ChannelKind, _ label: String) -> String {
        if label.contains("cerrado") || label.contains("closed") { return "circle.slash" }
        if label.contains("abierto") || label.contains("open") { return "circle" }
        if label.contains("strobe") || label.contains("estrob") { return "bolt.fill" }
        if label.contains("rot") || label.contains("rotaci") { return "arrow.triangle.2.circlepath" }
        switch kind {
        case .prism: return "triangle"
        case .shutter: return "camera.aperture"
        case .control: return "gearshape"
        default: return "square.grid.2x2"
        }
    }
}
