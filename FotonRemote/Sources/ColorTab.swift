import FotonCore
import SwiftUI

/// Color of the selection, like Foton's color panel: hue/saturation wheel, brightness, saturation and RGB faders,
/// the extra emitters, mixing on the white emitter, and the swatch library. Everything goes to the programmer.
struct ColorTab: View {
    @Environment(FotonLink.self) private var link
    @Environment(\.ui) private var ui
    /// RGBW fixtures put the common part of R, G and B on the white emitter.
    @AppStorage("colorUseWhite") private var useWhite = true

    var body: some View {
        let s = link.status
        let wheels = s.params.filter { $0.kind == "colorWheel" }
        Group {
            if s.selectionColor.count >= 3 {
                let color = RGB(s.selectionColor[0], s.selectionColor[1], s.selectionColor[2])
                GeometryReader { geo in
                    // The wheel takes all the height left by the title and the controls under it,
                    // up to 40% of the width so the faders and the library still fit.
                    let wheel = max(min(geo.size.height - 200 * ui, geo.size.width * 0.4), 200 * ui)
                    HStack(alignment: .top, spacing: 8 * ui) {
                        wheelColumn(color, status: s, wheel: wheel)
                        faderColumn(color, status: s)
                        rightColumn(wheels: wheels, library: true)
                    }
                }
            } else if !wheels.isEmpty {
                // Color wheel fixtures: the slots as buttons instead of a fader.
                HStack(alignment: .top, spacing: 8 * ui) {
                    VStack(alignment: .leading, spacing: 8 * ui) {
                        Text(s.selectionTitle).font(.system(size: 17 * ui, weight: .bold, design: .rounded)).lineLimit(2)
                        Text("Rueda de color: toca un color").font(.caption2).foregroundStyle(Palette.dim)
                        Spacer(minLength: 0)
                        PadButton(lit: false, tint: Palette.preset, onPress: { link.send(.storePreset(feature: 4)) }) {
                            Text("GUARDAR COMO PRESET")
                        }
                        .frame(height: 40 * ui)
                    }
                    .padding(10 * ui)
                    .frame(width: 220 * ui)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Palette.panel))
                    rightColumn(wheels: wheels, library: false)
                }
            } else {
                VStack(spacing: 10 * ui) {
                    Image(systemName: "paintpalette").font(.system(size: 40 * ui)).foregroundStyle(Palette.dim)
                    Text(s.selectionCount == 0 ? "Sin selección" : "Sin luminarias de color")
                        .font(.system(size: 17 * ui, weight: .bold, design: .rounded))
                    Text("Selecciona luminarias RGB, RGBW o CMY en la Planta o con los grupos.")
                        .font(.callout).foregroundStyle(Palette.dim)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func apply(_ c: RGB) {
        link.setColor(c, useWhite: useWhite)
    }

    // MARK: Wheel

    private func wheelColumn(_ color: RGB, status s: RemoteStatus, wheel: CGFloat) -> some View {
        let hsb = color.hsb
        return VStack(alignment: .leading, spacing: 8 * ui) {
            VStack(alignment: .leading, spacing: 0) {
                Text(s.selectionTitle).font(.system(size: 17 * ui, weight: .bold, design: .rounded)).lineLimit(1)
                Text("El color actúa sobre toda la selección").font(.caption2).foregroundStyle(Palette.dim)
            }
            HueWheel(hue: hsb.h, saturation: hsb.s, brightness: hsb.b,
                     onChange: { h, sat in apply(RGB(hue: h, saturation: sat, brightness: max(hsb.b, 0.05))) },
                     onEnd: { link.releaseColor() })
                .frame(width: wheel, height: wheel)
            HStack(spacing: 8 * ui) {
                RoundedRectangle(cornerRadius: 6).fill(Color(red: color.r, green: color.g, blue: color.b))
                    .frame(width: 44 * ui, height: 28 * ui)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line))
                Text(color.hex).font(.system(size: 14 * ui, weight: .semibold, design: .monospaced))
                Spacer(minLength: 0)
            }
            Toggle(isOn: $useWhite) {
                Text("Mezclar con blanco").font(.system(size: 13 * ui, weight: .semibold)).lineLimit(1)
            }
            .tint(Palette.speed)
            PadButton(lit: false, tint: Palette.preset, onPress: { link.send(.storePreset(feature: 4)) }) {
                Text("GUARDAR COMO PRESET")
            }
            .frame(height: 40 * ui)
        }
        .padding(10 * ui)
        .frame(width: wheel + 20 * ui)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.panel))
    }

    // MARK: Faders

    private func faderColumn(_ color: RGB, status s: RemoteStatus) -> some View {
        let hsb = color.hsb
        let emitters = ["k:white", "k:amber", "k:uv", "k:lime"]
            .filter { id in !(id == "k:white" && useWhite) }
            .compactMap { id in s.params.first { $0.id == id } }
        return HStack(spacing: 6 * ui) {
            fader("Brillo", hsb.b, tint: .gray) { apply(RGB(hue: hsb.h, saturation: hsb.s, brightness: $0)) }
            fader("Sat.", hsb.s, tint: Color(hue: hsb.h, saturation: 1, brightness: 1)) {
                apply(RGB(hue: hsb.h, saturation: $0, brightness: hsb.b))
            }
            Rectangle().fill(Palette.line).frame(width: 1).padding(.vertical, 10 * ui)
            fader("Rojo", color.r, tint: .red) { apply(RGB($0, color.g, color.b)) }
            fader("Verde", color.g, tint: .green) { apply(RGB(color.r, $0, color.b)) }
            fader("Azul", color.b, tint: .blue) { apply(RGB(color.r, color.g, $0)) }
            ForEach(emitters, id: \.id) { p in
                VStack(spacing: 4 * ui) {
                    Fader(value: p.value, tint: emitterTint(p.id), label: { _ in p.display },
                          onChange: { link.setParam(p.id, $0) }, onRelease: { link.releaseParam(p.id) })
                    Text(p.label).font(.system(size: 11 * ui, weight: .semibold))
                        .foregroundStyle(p.programmed ? Palette.flash : Palette.dim).lineLimit(1)
                }
                .frame(width: 62 * ui)
            }
        }
        .padding(10 * ui)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.panel))
    }

    private func fader(_ label: String, _ value: Double, tint: Color, set: @escaping (Double) -> Void) -> some View {
        VStack(spacing: 4 * ui) {
            Fader(value: value, tint: tint, label: { "\(Int(($0 * 100).rounded()))%" },
                  onChange: set, onRelease: { link.releaseColor() })
            Text(label).font(.system(size: 11 * ui, weight: .semibold)).foregroundStyle(Palette.dim).lineLimit(1)
        }
        .frame(width: 62 * ui)
    }

    private func emitterTint(_ id: String) -> Color {
        switch id {
        case "k:uv": .purple
        case "k:amber": .orange
        case "k:lime": Color(red: 0.7, green: 1, blue: 0.2)
        default: .white
        }
    }

    // MARK: Wheels and library

    /// The color wheels' slots (one section per wheel), then the swatch library for color-mixing fixtures.
    private func rightColumn(wheels: [RemoteStatus.Param], library showLibrary: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14 * ui) {
                ForEach(wheels, id: \.id) { wheel in
                    WheelSlots(param: wheel)
                }
                if showLibrary { library }
            }
        }
        .padding(10 * ui)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.panel))
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 8 * ui) {
            Text("BIBLIOTECA").font(.caption.bold()).foregroundStyle(Palette.dim)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84 * ui), spacing: 8 * ui)], spacing: 8 * ui) {
                    ForEach(ColorSwatch.library, id: \.name) { swatch in
                        Button {
                            Haptics.tap()
                            apply(swatch.color)
                            link.releaseColor()
                        } label: {
                            VStack(spacing: 4 * ui) {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color(red: swatch.color.r, green: swatch.color.g, blue: swatch.color.b))
                                    .frame(height: 40 * ui)
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.line))
                                Text(swatch.name).font(.system(size: 11 * ui, weight: .semibold))
                                    .foregroundStyle(Palette.text).lineLimit(1).minimumScaleFactor(0.7)
                            }
                            .padding(6 * ui)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Palette.well))
                        }
                        .buttonStyle(.plain)
                    }
                }
        }
    }
}

/// A color wheel's slots as buttons: the slot's color (half and half for split positions), its name, lit when the
/// wheel is there. Without slots in the profile (shows imported before), a fader and a hint.
struct WheelSlots: View {
    @Environment(FotonLink.self) private var link
    @Environment(\.ui) private var ui
    let param: RemoteStatus.Param

    var body: some View {
        VStack(alignment: .leading, spacing: 8 * ui) {
            HStack {
                Text("RUEDA · \(param.label.uppercased())").font(.caption.bold())
                    .foregroundStyle(param.programmed ? Palette.flash : Palette.dim)
                Spacer()
                Text(param.display).font(.caption.monospacedDigit()).foregroundStyle(Palette.dim).lineLimit(1)
            }
            if param.steps.isEmpty {
                HStack(spacing: 10 * ui) {
                    Fader(value: param.value, tint: Palette.speed, label: { _ in param.display },
                          onChange: { link.setParam(param.id, $0) }, onRelease: { link.releaseParam(param.id) })
                        .frame(width: 62 * ui, height: 220 * ui)
                    Text("Este perfil no trae los colores de la rueda. Vuelve a importar su GDTF en STROB3 y cambia el tipo de estas luminarias para tener los botones.")
                        .font(.callout).foregroundStyle(Palette.dim)
                }
            } else {
                let dmx = Int((param.value * 255).rounded())
                let current = param.steps.last { $0.dmx <= dmx }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92 * ui), spacing: 8 * ui)], spacing: 8 * ui) {
                    ForEach(Array(param.steps.enumerated()), id: \.offset) { _, step in
                        Button {
                            Haptics.tap()
                            link.setParam(param.id, Double(step.dmx) / 255)
                            link.releaseParam(param.id)
                        } label: {
                            VStack(spacing: 4 * ui) {
                                SlotSwatch(step: step).frame(width: 40 * ui, height: 40 * ui)
                                Text(step.label.isEmpty ? "\(step.dmx)" : step.label)
                                    .font(.system(size: 11 * ui, weight: .semibold))
                                    .foregroundStyle(step == current ? Color.black : Palette.text)
                                    .lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity, minHeight: 78 * ui)
                            .padding(4 * ui)
                            .background(RoundedRectangle(cornerRadius: 10).fill(step == current ? Palette.text : Palette.well))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// The color of a wheel slot: Foton's color, or one guessed from the name; split positions ("red/yellow") in halves.
struct SlotSwatch: View {
    let step: RemoteStatus.Step

    var body: some View {
        let halves = step.label.split(separator: "/").map { ColorSwatch.guess(String($0)) }
        ZStack {
            if halves.count == 2 {
                Circle().fill(swatch(halves[0]))
                Circle().fill(swatch(halves[1])).mask(HStack(spacing: 0) { Color.clear; Color.black })
            } else if let rgb = step.color.flatMap(RGB.init(hex:)) ?? ColorSwatch.guess(step.label) {
                Circle().fill(Color(red: rgb.r, green: rgb.g, blue: rgb.b))
            } else {
                Circle().fill(Palette.panel)
                Image(systemName: "circle.lefthalf.filled").foregroundStyle(Palette.dim)
            }
        }
        .overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 1))
    }

    private func swatch(_ rgb: RGB?) -> Color {
        rgb.map { Color(red: $0.r, green: $0.g, blue: $0.b) } ?? Color(white: 0.35)
    }
}


/// Hue around, saturation from the center out. Drag anywhere on it (absolute: the knob goes under the finger).
struct HueWheel: View {
    let hue: Double
    let saturation: Double
    let brightness: Double
    let onChange: (Double, Double) -> Void
    var onEnd: () -> Void = {}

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
                let knob = Path(ellipseIn: CGRect(x: p.x - 11, y: p.y - 11, width: 22, height: 22))
                ctx.stroke(knob, with: .color(.black), lineWidth: 4)
                ctx.stroke(knob, with: .color(.white), lineWidth: 2)
            }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let dx = value.location.x - center.x, dy = value.location.y - center.y
                    var h = atan2(dy, dx) / (2 * .pi)
                    if h < 0 { h += 1 }
                    onChange(h, min(hypot(dx, dy) / max(radius, 1), 1))
                }
                .onEnded { _ in onEnd() })
        }
    }
}
