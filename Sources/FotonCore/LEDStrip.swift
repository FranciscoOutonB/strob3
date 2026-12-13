import Foundation
import simd

/// Color layout of one LED pixel, in the order its channels come on the wire.
public enum LEDPixelType: String, Codable, CaseIterable, Sendable {
    case rgb = "RGB"
    case grb = "GRB"
    case rgbw = "RGBW"
    case grbw = "GRBW"
    case rgbcw = "RGB + frío + cálido"
    case white = "Blanco"

    /// Channel functions of one pixel, in DMX order.
    public var kinds: [ChannelKind] {
        switch self {
        case .rgb: [.red, .green, .blue]
        case .grb: [.green, .red, .blue]
        case .rgbw: [.red, .green, .blue, .white]
        case .grbw: [.green, .red, .blue, .white]
        case .rgbcw: [.red, .green, .blue, .coolWhite, .warmWhite]
        case .white: [.white]
        }
    }

    public var channelsPerPixel: Int { kinds.count }

    /// Whole pixels that fit in one universe (a pixel is never split across universes).
    public var pixelsPerUniverse: Int { DMXRenderer.universeSize / channelsPerPixel }

    private var shortName: String {
        switch self {
        case .rgbcw: "RGBCW"
        case .white: "W"
        default: rawValue
        }
    }

    /// Channel name of `kind` on pixel `n` ("R 12").
    func channelName(_ kind: ChannelKind, pixel n: Int) -> String {
        let letter: String = switch kind {
        case .red: "R"
        case .green: "G"
        case .blue: "B"
        case .white: "W"
        case .coolWhite: "CW"
        case .warmWhite: "WW"
        default: kind.label
        }
        return "\(letter) \(n)"
    }

    /// Profile name for a run of `pixels` of this type.
    func profileName(pixels: Int) -> String { "Tira LED \(shortName) \(pixels) px" }
}

/// What the strip tool draws: a polyline on the plan at one height, with its pixels and patch.
/// `make` turns it into fixtures: one per universe the strip spans, each with one cell per pixel and the piece of
/// the line its pixels sit on (`Fixture.stripPath`), so pixel patterns, followers and the 3D view see the real shape.
public struct LEDStripSpec: Hashable, Sendable {
    public var name: String
    /// The line in world meters (at least two points).
    public var points: [Vec3]
    /// Pixels (individually controllable segments) along the whole line.
    public var pixels: Int
    public var type: LEDPixelType
    /// Start universe and address of the first pixel; universe 0 = not patched.
    public var universe: Int
    public var address: Int

    public init(name: String, points: [Vec3], pixels: Int, type: LEDPixelType, universe: Int, address: Int) {
        self.name = name
        self.points = points
        self.pixels = pixels
        self.type = type
        self.universe = universe
        self.address = address
    }

    public var length: Double { LEDStrip.length(points) }

    /// Pixels per universe run: (first pixel index, count, universe, address). The first run starts at the given
    /// address and fills that universe; every next one starts at address 1 of the next universe, like pixel
    /// controllers expect.
    public var runs: [(first: Int, count: Int, universe: Int, address: Int)] {
        let cpp = type.channelsPerPixel
        let total = max(pixels, 1)
        var result: [(Int, Int, Int, Int)] = []
        var first = 0
        guard universe >= 1 else {
            while first < total {
                let n = min(type.pixelsPerUniverse, total - first)
                result.append((first, n, 0, 0))
                first += n
            }
            return result
        }
        var u = universe, a = min(max(address, 1), 512)
        if (513 - a) / cpp < 1 { u += 1; a = 1 }
        while first < total {
            let n = min((513 - a) / cpp, total - first)
            result.append((first, n, u, a))
            first += n
            u += 1
            a = 1
        }
        return result
    }
}

public enum LEDStrip {
    /// A strip profile: `pixels` cells, each with the type's channels, numbered explicitly (cell = pixel).
    public static func profile(type: LEDPixelType, pixels: Int) -> FixtureProfile {
        let n = max(pixels, 1)
        var channels: [ChannelDefinition] = []
        channels.reserveCapacity(n * type.channelsPerPixel)
        for p in 1...n {
            for kind in type.kinds {
                var c = ChannelDefinition(name: type.channelName(kind, pixel: p), kind: kind)
                c.cell = p
                channels.append(c)
            }
        }
        return FixtureProfile(manufacturer: "Foton", name: type.profileName(pixels: n), beamAngleMin: 120, beamAngleMax: 120,
                              modes: [FixtureMode(name: "\(n) px · \(n * type.channelsPerPixel) ch", channels: channels)])
    }

    /// Builds the fixtures of a strip, numbered from `firstNumber`.
    public static func make(_ spec: LEDStripSpec, firstNumber: Int) -> [Fixture] {
        let points = spec.points.count >= 2 ? spec.points : [spec.points.first ?? .zero, spec.points.first ?? .zero]
        let total = max(spec.pixels, 1)
        let length = Self.length(points)
        let pitch = length / Double(total)
        let runs = spec.runs
        return runs.enumerated().map { i, run in
            let from = Double(run.first) * pitch, to = Double(run.first + run.count) * pitch
            let piece = subPath(points, from: from, to: to)
            let center = point(points, at: (from + to) / 2)
            var f = Fixture(name: runs.count == 1 ? spec.name : "\(spec.name).\(i + 1)",
                            profile: profile(type: spec.type, pixels: run.count),
                            universe: run.universe, address: run.address, position: center)
            f.number = firstNumber + i
            f.stripPath = piece.map { Vec3($0.x - center.x, $0.y - center.y, $0.z - center.z) }
            f.state[.intensity] = 1
            return f
        }
    }

    // MARK: Polyline geometry

    public static func length(_ points: [Vec3]) -> Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + simd_distance($1.0.simd, $1.1.simd) }
    }

    /// The point `distance` meters along the line (clamped to its ends).
    public static func point(_ points: [Vec3], at distance: Double) -> Vec3 {
        guard let first = points.first else { return .zero }
        var left = max(distance, 0)
        for (a, b) in zip(points, points.dropFirst()) {
            let d = simd_distance(a.simd, b.simd)
            if left <= d, d > 0 {
                let p = a.simd + (b.simd - a.simd) * (left / d)
                return Vec3(p.x, p.y, p.z)
            }
            left -= d
        }
        return points.last ?? first
    }

    /// The piece of the line between two distances, with its inner corners.
    public static func subPath(_ points: [Vec3], from: Double, to: Double) -> [Vec3] {
        var result = [point(points, at: from)]
        var walked = 0.0
        for (a, b) in zip(points, points.dropFirst()) {
            walked += simd_distance(a.simd, b.simd)
            if walked > from + 1e-9, walked < to - 1e-9 { result.append(b) }
        }
        result.append(point(points, at: to))
        return result
    }

    /// Centers of `count` pixels spread evenly along the line (each sits in the middle of its share).
    public static func pixelPoints(_ points: [Vec3], count: Int) -> [Vec3] {
        guard count > 0 else { return [] }
        let pitch = length(points) / Double(count)
        return (0..<count).map { point(points, at: (Double($0) + 0.5) * pitch) }
    }

    /// The same line stretched or shortened to `length`, keeping its first point and its shape.
    public static func resized(_ points: [Vec3], to length: Double) -> [Vec3] {
        let current = Self.length(points)
        guard let first = points.first, current > 1e-9, length > 0 else { return points }
        let k = length / current
        return points.map { Vec3(first.x + ($0.x - first.x) * k, first.y + ($0.y - first.y) * k, first.z + ($0.z - first.z) * k) }
    }
}

extension Fixture {
    /// Drawn LED strips carry the line their pixels sit on.
    public var isStrip: Bool { stripPath != nil }

    /// The strip's line in world meters (position and mounting rotation applied); empty for other fixtures.
    public var stripWorldPath: [Vec3] {
        guard let path = stripPath else { return [] }
        let o = Spatial.orientation(rotation)
        return path.map { let p = position.simd + o.act($0.simd); return Vec3(p.x, p.y, p.z) }
    }

    /// Where each cell sits in the fixture's own frame (index = cell − 1): along the strip's line, or spread over
    /// local X for a bar `barLength` long. Empty without cells.
    public func cellLocalPoints(barLength: Double) -> [SIMD3<Double>] {
        let n = mode.cellCount
        if let path = stripPath {
            return LEDStrip.pixelPoints(path, count: max(n, 1)).map(\.simd)
        }
        return cellOffsets(length: barLength).map { SIMD3($0, 0, 0) }
    }
}

extension Fixture {
    /// Light a strip pixel gives off (RGB 0…1, before the grand master): its colors with the whites added, scaled
    /// by the fixture's and the cell's intensity like the DMX output's virtual dimmer.
    public func stripPixelColor(cell n: Int) -> SIMD3<Double> {
        let s = state
        let white = max(s.value(.white, cell: n), (s.value(.coolWhite, cell: n) + s.value(.warmWhite, cell: n)) / 2)
        let rgb = mode.has(.red)
            ? SIMD3(s.value(.red, cell: n), s.value(.green, cell: n), s.value(.blue, cell: n)) + SIMD3(repeating: white)
            : SIMD3(1, 0.95, 0.85) * white
        let level = s[.intensity] * (s.cells[n]?.values[.intensity] ?? 1)
        return simd_min(rgb, SIMD3(repeating: 1)) * level
    }
}
