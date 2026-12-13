import Foundation

/// An RGB color, components 0…1.
public struct RGB: Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = min(max(r, 0), 1)
        self.g = min(max(g, 0), 1)
        self.b = min(max(b, 0), 1)
    }

    /// Hue, saturation and brightness, all 0…1.
    public var hsb: (h: Double, s: Double, b: Double) {
        let maxV = max(r, g, b), minV = min(r, g, b), delta = maxV - minV
        var h = 0.0
        if delta > 1e-9 {
            if maxV == r { h = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxV == g { h = (b - r) / delta + 2 }
            else { h = (r - g) / delta + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return (h, maxV > 0 ? delta / maxV : 0, maxV)
    }

    public init(hue: Double, saturation: Double, brightness: Double) {
        let h = (hue - hue.rounded(.down)) * 6
        let s = min(max(saturation, 0), 1), v = min(max(brightness, 0), 1)
        let c = v * s
        let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let m = v - c
        let (r, g, b): (Double, Double, Double)
        switch Int(h) {
        case 0: (r, g, b) = (c, x, 0)
        case 1: (r, g, b) = (x, c, 0)
        case 2: (r, g, b) = (0, c, x)
        case 3: (r, g, b) = (0, x, c)
        case 4: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        self.init(r + m, g + m, b + m)
    }

    /// Splits the color into RGB + white emitter: the common part of R, G and B goes to white.
    public var withWhiteExtracted: (rgb: RGB, white: Double) {
        let w = min(r, g, b)
        return (RGB(r - w, g - w, b - w), w)
    }

    /// From a GDTF CIE color "x,y,Y" (Y 0…100), normalized so the strongest channel is 1: a wheel slot's hue
    /// and saturation, not how much light it passes (a deep blue filter would otherwise come out black).
    public init?(cie: String) {
        let v = cie.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard v.count >= 2, v[1] > 0 else { return nil }
        let x = v[0], y = v[1], big = 1.0
        let X = x * big / y, Z = (1 - x - y) * big / y
        let lin = [3.2406 * X - 1.5372 * big - 0.4986 * Z,
                   -0.9689 * X + 1.8758 * big + 0.0415 * Z,
                   0.0557 * X - 0.2040 * big + 1.0570 * Z].map { max($0, 0) }
        guard let top = lin.max(), top > 0 else { return nil }
        let rgb = lin.map { c -> Double in
            let n = c / top
            return n <= 0.0031308 ? 12.92 * n : 1.055 * pow(n, 1 / 2.4) - 0.055
        }
        self.init(rgb[0], rgb[1], rgb[2])
    }

    /// Hex like "#FF8800".
    public var hex: String {
        String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    public init?(hex: String) {
        let s = hex.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }
}

/// Common lighting colors, as approximate RGB.
public struct ColorSwatch: Hashable, Sendable {
    public let name: String
    public let color: RGB

    public static let library: [ColorSwatch] = [
        ColorSwatch(name: "Blanco", color: RGB(1, 1, 1)),
        ColorSwatch(name: "Blanco cálido", color: RGB(1, 0.86, 0.68)),
        ColorSwatch(name: "CTO ½", color: RGB(1, 0.78, 0.55)),
        ColorSwatch(name: "CTO", color: RGB(1, 0.66, 0.36)),
        ColorSwatch(name: "Paja", color: RGB(1, 0.9, 0.5)),
        ColorSwatch(name: "Amarillo", color: RGB(1, 0.85, 0)),
        ColorSwatch(name: "Ámbar", color: RGB(1, 0.55, 0)),
        ColorSwatch(name: "Naranja", color: RGB(1, 0.35, 0)),
        ColorSwatch(name: "Rojo", color: RGB(1, 0, 0)),
        ColorSwatch(name: "Rojo sangre", color: RGB(0.7, 0, 0.05)),
        ColorSwatch(name: "Rosa", color: RGB(1, 0.35, 0.6)),
        ColorSwatch(name: "Magenta", color: RGB(1, 0, 1)),
        ColorSwatch(name: "Lavanda", color: RGB(0.7, 0.55, 1)),
        ColorSwatch(name: "Violeta", color: RGB(0.5, 0, 1)),
        ColorSwatch(name: "Congo", color: RGB(0.25, 0, 0.85)),
        ColorSwatch(name: "Azul profundo", color: RGB(0, 0, 1)),
        ColorSwatch(name: "Azul", color: RGB(0, 0.35, 1)),
        ColorSwatch(name: "CTB", color: RGB(0.75, 0.85, 1)),
        ColorSwatch(name: "Azul acero", color: RGB(0.45, 0.65, 1)),
        ColorSwatch(name: "Cian", color: RGB(0, 1, 1)),
        ColorSwatch(name: "Turquesa", color: RGB(0, 0.85, 0.7)),
        ColorSwatch(name: "Verde", color: RGB(0, 1, 0)),
        ColorSwatch(name: "Verde menta", color: RGB(0.5, 1, 0.65)),
        ColorSwatch(name: "Lima", color: RGB(0.7, 1, 0)),
    ]

    /// A color for a wheel slot named after one ("Red", "Deep blue", "CTO", "Rojo"…), when the profile has none.
    public static func guess(_ label: String) -> RGB? {
        let l = label.lowercased()
        let table: [([String], RGB)] = [
            (["blanco", "white", "open", "abierto"], RGB(1, 1, 1)),
            (["rojo", "red"], RGB(1, 0, 0)), (["naranja", "orange"], RGB(1, 0.5, 0)),
            (["ámbar", "amber", "cto"], RGB(1, 0.7, 0.3)), (["amarillo", "yellow"], RGB(1, 0.9, 0)),
            (["lima", "lime"], RGB(0.7, 1, 0.2)), (["verde", "green"], RGB(0, 0.8, 0.2)),
            (["cian", "cyan", "turquesa", "turquoise"], RGB(0, 1, 1)), (["azul", "blue", "ctb"], RGB(0.1, 0.3, 1)),
            (["magenta"], RGB(1, 0, 0.8)), (["rosa", "pink"], RGB(1, 0.45, 0.7)),
            (["morado", "violeta", "purple", "lavanda", "lavender", "uv"], RGB(0.6, 0.2, 1)),
        ]
        return table.first { words, _ in words.contains(where: l.contains) }?.1
    }
}
