import FotonCore
import SwiftUI

/// Color picker for the selection, laid out for the bottom panel: hue/saturation wheel, brightness and
/// emitter faders, and a swatch library. Everything writes to the programmer.
struct ColorPanel: View {
    @Environment(ShowController.self) private var controller
    @AppStorage("colorUseWhite") private var useWhite = true
    @State private var hexText = ""

    var body: some View {
        let fixtures = controller.selectedFixtures.filter { $0.mode.has(.red) || $0.mode.has(.cyan) }
        Group {
            if let color = controller.selectionColor, let first = fixtures.first {
                let hsb = color.hsb
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(fixtures.count == 1 ? first.name : "\(fixtures.count) luminarias").font(.headline).lineLimit(1)
                        HueWheel(hue: hsb.h, saturation: hsb.s, brightness: hsb.b) { h, s in
                            apply(RGB(hue: h, saturation: s, brightness: max(hsb.b, 0.05)))
                        }
                        // Grows with the cell: as big as the column's width and the drawer's height allow.
                        .aspectRatio(1, contentMode: .fit)
                        .frame(minWidth: 120, maxWidth: .infinity, minHeight: 120, maxHeight: .infinity)
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 4).fill(Color(rgb: color)).frame(width: 26, height: 20)
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.secondary.opacity(0.5)))
                            TextField("#RRGGBB", text: $hexText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 80)
                                .onSubmit { if let c = RGB(hex: hexText) { apply(c) } }
                        }
                        Toggle("Mezclar con blanco", isOn: $useWhite)
                            .controlSize(.small)
                            .help("En luminarias RGBW la parte común de R, G y B sale por el emisor blanco: más brillo y mejor calidad de luz")
                    }
                    .frame(minWidth: 190, maxWidth: controller.workMode == .show ? 520 : 320, maxHeight: .infinity, alignment: .topLeading)
                    .padding(10)
                    // In Show only the wheel and the swatches: the faders are for building looks.
                    if controller.workMode == .design {
                    Divider()
                    HStack(alignment: .top, spacing: 4) {
                        fader("Brillo", value: hsb.b, tint: .gray) { apply(RGB(hue: hsb.h, saturation: hsb.s, brightness: $0)) }
                        fader("Sat.", value: hsb.s, tint: Color(rgb: RGB(hue: hsb.h, saturation: 1, brightness: 1))) {
                            apply(RGB(hue: hsb.h, saturation: $0, brightness: hsb.b))
                        }
                        Divider()
                        fader("Rojo", value: color.r, tint: .red) { apply(RGB($0, color.g, color.b)) }
                        fader("Verde", value: color.g, tint: .green) { apply(RGB(color.r, $0, color.b)) }
                        fader("Azul", value: color.b, tint: .blue) { apply(RGB(color.r, color.g, $0)) }
                        ForEach(extraEmitters(first), id: \.self) { kind in emitter(kind, first) }
                    }
                    .padding(10)
                    .fixedSize(horizontal: true, vertical: false)
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Biblioteca").font(.caption.bold()).foregroundStyle(.secondary)
                            Spacer()
                            Button("Guardar como preset") { controller.storePreset(.color) }
                                .controlSize(.small)
                                .help("Guarda el color de la selección en el pool 4 (Color)")
                        }
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 60), spacing: 6)], spacing: 6) {
                                ForEach(ColorSwatch.library, id: \.name) { swatch in
                                    Button { apply(swatch.color) } label: {
                                        VStack(spacing: 2) {
                                            RoundedRectangle(cornerRadius: 5).fill(Color(rgb: swatch.color)).frame(height: 22)
                                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.4)))
                                            Text(swatch.name).font(.system(size: 9)).lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .help(swatch.name)
                                }
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity)
                }
                .onAppear { hexText = color.hex }
                .onChange(of: color) { _, c in hexText = c.hex }
            } else {
                ContentUnavailableView("Sin luminarias de color", systemImage: "paintpalette",
                                       description: Text("Selecciona luminarias RGB, RGBW o CMY."))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(minHeight: 150, idealHeight: InspectorView.height, maxHeight: .infinity)
        .background(.background)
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
