import FotonCore
import SwiftUI

/// Color picker for the selection: hue/saturation wheel, brightness, emitter faders and a swatch library.
/// Everything writes to the programmer.
struct ColorWindow: View {
    @Environment(ShowController.self) private var controller
    @AppStorage("colorUseWhite") private var useWhite = true
    @State private var hexText = ""

    var body: some View {
        let _ = controller.liveRevision
        let fixtures = controller.selectedFixtures.filter { $0.mode.has(.red) || $0.mode.has(.cyan) }
        if let color = controller.selectionColor, let first = fixtures.first {
            let hsb = color.hsb
            HStack(alignment: .top, spacing: 18) {
                VStack(spacing: 12) {
                    HueWheel(hue: hsb.h, saturation: hsb.s, brightness: hsb.b) { h, s in
                        apply(RGB(hue: h, saturation: s, brightness: max(hsb.b, 0.05)))
                    }
                    .frame(width: 260, height: 260)
                    HStack {
                        RoundedRectangle(cornerRadius: 6).fill(Color(rgb: color)).frame(width: 44, height: 28)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.5)))
                        TextField("#RRGGBB", text: $hexText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                            .onSubmit { if let c = RGB(hex: hexText) { apply(c) } }
                        Text("H \(Int(hsb.h * 360))° S \(Int(hsb.s * 100))%")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Toggle("Mezclar con blanco (RGBW)", isOn: $useWhite)
                        .help("En luminarias con emisor blanco, la parte común de R, G y B sale por el blanco: más brillo y mejor calidad de luz")
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(fixtures.count == 1 ? first.name : "\(fixtures.count) luminarias")").font(.headline)
                    HStack(alignment: .top, spacing: 4) {
                        fader("Brillo", value: hsb.b, tint: .gray) { apply(RGB(hue: hsb.h, saturation: hsb.s, brightness: $0)) }
                        fader("Sat.", value: hsb.s, tint: Color(rgb: RGB(hue: hsb.h, saturation: 1, brightness: 1))) {
                            apply(RGB(hue: hsb.h, saturation: $0, brightness: hsb.b))
                        }
                        Divider().frame(height: 150)
                        fader("Rojo", value: color.r, tint: .red) { apply(RGB($0, color.g, color.b)) }
                        fader("Verde", value: color.g, tint: .green) { apply(RGB(color.r, $0, color.b)) }
                        fader("Azul", value: color.b, tint: .blue) { apply(RGB(color.r, color.g, $0)) }
                        ForEach(extraEmitters(first), id: \.self) { kind in emitter(kind, first) }
                    }
                    .frame(height: 190)
                    Text("Biblioteca").font(.caption.bold()).foregroundStyle(.secondary)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 6), count: 6), spacing: 6) {
                        ForEach(ColorSwatch.library, id: \.name) { swatch in
                            Button { apply(swatch.color) } label: {
                                VStack(spacing: 2) {
                                    RoundedRectangle(cornerRadius: 5).fill(Color(rgb: swatch.color)).frame(height: 26)
                                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.4)))
                                    Text(swatch.name).font(.system(size: 9)).lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .help(swatch.name)
                        }
                    }
                    HStack {
                        Button("Guardar como preset de color") { controller.storePreset(.color) }
                            .help("Guarda el color de la selección en el pool 4 (Color)")
                        Button("Clear") { controller.clearProgrammer() }
                    }
                }
            }
            .padding(16)
            .onAppear { hexText = color.hex }
            .onChange(of: color) { _, c in hexText = c.hex }
        } else {
            ContentUnavailableView("Sin luminarias de color", systemImage: "paintpalette",
                                   description: Text("Selecciona luminarias RGB, RGBW o CMY."))
                .frame(width: 420, height: 300)
        }
    }

    private func apply(_ color: RGB) {
        controller.setSelectionColor(color, useWhite: useWhite)
    }

    private func fader(_ label: String, value: Double, tint: Color, set: @escaping (Double) -> Void) -> some View {
        VerticalFader(label: label, value: Binding(get: { value }, set: set),
                      display: "\(Int((value * 100).rounded()))%", tint: tint)
    }

    /// Emitters beyond RGB that the first fixture has.
    private func extraEmitters(_ f: Fixture) -> [ChannelKind] {
        [ChannelKind.white, .amber, .uv, .lime].filter { f.mode.has($0) && !($0 == .white && useWhite) }
    }

    private func emitter(_ kind: ChannelKind, _ first: Fixture) -> some View {
        let value = controller.programmedFixture(first.id)?.state[kind] ?? 0
        return VerticalFader(label: kind.label,
                             value: Binding(get: { value }, set: { v in controller.program { p, f in
                                 if f.mode.has(kind) { p.values[kind] = v }
                             } }),
                             display: "\(Int((value * 100).rounded()))%",
                             tint: kind == .uv ? .purple : kind == .amber ? .orange : kind == .lime ? .yellow : .white)
    }
}

/// Hue around, saturation from the center out. Drag anywhere on it.
private struct HueWheel: View {
    let hue: Double
    let saturation: Double
    let brightness: Double
    let onChange: (Double, Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let radius = size / 2
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            Canvas { ctx, _ in
                let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: size, height: size))
                let hues = (0...12).map { Color(hue: Double($0) / 12, saturation: 1, brightness: 1) }
                ctx.fill(circle, with: .conicGradient(Gradient(colors: hues), center: center, angle: .zero))
                ctx.fill(circle, with: .radialGradient(Gradient(colors: [.white, .white.opacity(0)]),
                                                       center: center, startRadius: 0, endRadius: radius))
                ctx.fill(circle, with: .color(.black.opacity(1 - max(brightness, 0.25))))
                let angle = hue * 2 * .pi
                let p = CGPoint(x: center.x + cos(angle) * saturation * radius, y: center.y + sin(angle) * saturation * radius)
                let knob = Path(ellipseIn: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
                ctx.stroke(knob, with: .color(.black), lineWidth: 3)
                ctx.stroke(knob, with: .color(.white), lineWidth: 1.5)
            }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let dx = value.location.x - center.x, dy = value.location.y - center.y
                var h = atan2(dy, dx) / (2 * .pi)
                if h < 0 { h += 1 }
                onChange(h, min(hypot(dx, dy) / radius, 1))
            })
        }
    }
}

extension Color {
    init(rgb: RGB) { self.init(red: rgb.r, green: rgb.g, blue: rgb.b) }
}

/// Opens the color window.
struct OpenColorButton: View {
    @Environment(\.openWindow) private var openWindow
    var label = "Ventana de color"

    var body: some View {
        Button(label) { openWindow(id: "color") }
            .keyboardShortcut("c", modifiers: [.command, .shift])
    }
}
