import Foundation
import simd

/// Parametric animations over the cells (pixels, zones) of several fixtures laid out in space: bars, rings,
/// plasma, noise, sparkles, fire… Each pixel gets a value 0…1 from its place and the time, then a color from
/// the gradient and/or a dimmer level.
public enum PixelPatternKind: String, Codable, CaseIterable, Sendable {
    case bars = "Barras"
    case wipe = "Barrido"
    case wave = "Ola"
    case rings = "Anillos"
    case spiral = "Espiral"
    case plasma = "Plasma"
    case noise = "Nube"
    case sparkle = "Destellos"
    case fire = "Fuego"
    case checker = "Ajedrez"
    case chase = "Chase"
    case colorScroll = "Color por posición"
}

/// Which plane the pixels are mapped on.
public enum PixelView: String, Codable, CaseIterable, Sendable {
    /// The plane the pixels actually spread on (a panel's face, a wall of bars…), whatever their rotation.
    case auto = "Auto"
    case front = "Frente"
    case top = "Planta"
    /// Ignores the rig: pixels in selection order on a grid (`columns` wide, or one row per fixture).
    case matrix = "Matriz"
}

/// What the pattern drives.
public enum PixelOutput: String, Codable, CaseIterable, Sendable {
    case color = "Color"
    case dimmer = "Dimmer"
    case both = "Color y dimmer"
}

public struct PixelEffect: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var fixtureIDs: [UUID]
    public var pattern: PixelPatternKind
    public var view: PixelView = .auto
    public var output: PixelOutput = .both
    /// Cycles per second (negative runs backwards).
    public var speed = 0.3
    /// Repetitions across the mapped area.
    public var scale = 2.0
    /// Direction of bars, waves and wipes, degrees (0 = left → right, 90 = bottom → top).
    public var angle = 0.0
    /// Lit share of a bar or ring, 0…1.
    public var width = 0.5
    /// Soft edges, 0 = hard.
    public var softness = 0.3
    /// How many sparkles light at once, 0…1.
    public var density = 0.15
    /// Centre for rings and spirals in the mapped area (0…1).
    public var centerU = 0.5
    public var centerV = 0.5
    public var gradient: [GradientStop] = GradientStop.presets[4].stops
    /// Lays each fixture's cells in a grid of this many columns (multizone panels); 0 = in a line.
    public var columns = 0
    public var invert = false
    public var bpmSync = false
    public var beatsPerCycle = 4.0
    /// Overall level of the effect over what's underneath, 0…1.
    public var level = 1.0
    public var running = true

    public init(name: String, fixtureIDs: [UUID], pattern: PixelPatternKind) {
        self.name = name
        self.fixtureIDs = fixtureIDs
        self.pattern = pattern
        switch pattern {
        case .fire: gradient = GradientStop.presets[1].stops; angle = 90
        case .sparkle: gradient = [GradientStop(0, 0, 0, 0), GradientStop(1, 1, 1, 1)]; output = .both; speed = 1
        case .colorScroll: gradient = GradientStop.presets[5].stops; output = .color; scale = 1
        case .noise, .plasma: gradient = GradientStop.presets[3].stops
        default: break
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, fixtureIDs, pattern, view, output, speed, scale, angle, width, softness, density, centerU, centerV
        case gradient, columns, invert, bpmSync, beatsPerCycle, level, running
    }

    /// Fields added later are optional so older shows keep opening.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PixelEffect(name: "", fixtureIDs: [], pattern: .bars)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        fixtureIDs = try c.decode([UUID].self, forKey: .fixtureIDs)
        pattern = try c.decode(PixelPatternKind.self, forKey: .pattern)
        view = try c.decodeIfPresent(PixelView.self, forKey: .view) ?? d.view
        output = try c.decodeIfPresent(PixelOutput.self, forKey: .output) ?? d.output
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? d.speed
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? d.scale
        angle = try c.decodeIfPresent(Double.self, forKey: .angle) ?? d.angle
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? d.width
        softness = try c.decodeIfPresent(Double.self, forKey: .softness) ?? d.softness
        density = try c.decodeIfPresent(Double.self, forKey: .density) ?? d.density
        centerU = try c.decodeIfPresent(Double.self, forKey: .centerU) ?? d.centerU
        centerV = try c.decodeIfPresent(Double.self, forKey: .centerV) ?? d.centerV
        gradient = try c.decodeIfPresent([GradientStop].self, forKey: .gradient) ?? d.gradient
        columns = try c.decodeIfPresent(Int.self, forKey: .columns) ?? 0
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? false
        bpmSync = try c.decodeIfPresent(Bool.self, forKey: .bpmSync) ?? false
        beatsPerCycle = try c.decodeIfPresent(Double.self, forKey: .beatsPerCycle) ?? 4
        level = try c.decodeIfPresent(Double.self, forKey: .level) ?? 1
        running = try c.decodeIfPresent(Bool.self, forKey: .running) ?? true
    }

    /// Animation clock in cycles.
    public func cycles(time: Double, beats: Double) -> Double {
        bpmSync ? beats / max(beatsPerCycle, 0.25) * (speed < 0 ? -1 : 1) : time * speed
    }

    // MARK: - Pixel map

    /// One pixel: a cell of a fixture (or the whole fixture when it has no cells), placed in 0…1.
    public struct Pixel: Hashable, Sendable {
        public let fixtureID: UUID
        public let cell: Int?
        public let u: Double
        public let v: Double
        /// Order along the selection (fixture order, then cells).
        public let order: Int
    }

    /// Size of a fixture face the cells are spread over (same as the 3D view's bars).
    public static let faceSize = 0.9

    /// Places every pixel of the effect's fixtures on the chosen plane, keeping proportions.
    public func pixels(_ fixtures: [Fixture]) -> [Pixel] {
        let byID = Dictionary(fixtures.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var raw: [(id: UUID, cell: Int?, world: SIMD3<Double>, fixture: Int, k: Int)] = []
        var cellsPerFixture: [Int] = []
        for id in fixtureIDs {
            guard let f = byID[id] else { continue }
            let n = f.mode.cellCount
            let orientation = Spatial.orientation(f.rotation)
            // Pixels are the cells with RGB (white-only zones over several pixels don't add positions).
            func cellsWith(_ kinds: Set<ChannelKind>) -> [Int] {
                (1...max(n, 1)).filter { c in n > 0 && zip(f.mode.channels, f.mode.cells).contains { $1 == c && kinds.contains($0.kind) } }
            }
            let rgbCells = cellsWith([.red, .green, .blue])
            let colorCells = rgbCells.isEmpty ? cellsWith(Set(ChannelKind.allCases.filter(\.isColor))) : rgbCells
            let cells: [Int?] = n > 1 ? colorCells.map { Optional($0) } : [nil]
            let count = cells.count
            cellsPerFixture.append(count)
            // Drawn strips: each pixel at its real spot along the line.
            let stripPoints = f.isStrip ? f.cellLocalPoints(barLength: Self.faceSize) : []
            for (k, cell) in cells.enumerated() {
                var local = SIMD3<Double>(0, 0, 0)
                if let cell, stripPoints.indices.contains(cell - 1) {
                    local = stripPoints[cell - 1]
                } else if cell != nil {
                    let L = Self.faceSize
                    if columns > 0, view != .matrix {
                        // Square zones, row by row from the top-left of the face.
                        let cols = min(columns, count), rows = (count + cols - 1) / cols
                        let pitch = L / Double(cols)
                        local.x = (Double(k % cols) - Double(cols - 1) / 2) * pitch
                        local.z = (Double(k / cols) - Double(rows - 1) / 2) * pitch
                    } else {
                        local.x = -L / 2 + (Double(k) + 0.5) * L / Double(count)
                    }
                }
                raw.append((id, cell, f.position.simd + orientation.act(local), cellsPerFixture.count - 1, k))
            }
        }
        guard !raw.isEmpty else { return [] }
        let points: [SIMD2<Double>]
        switch view {
        case .front: points = raw.map { SIMD2($0.world.x, $0.world.y) }
        case .top: points = raw.map { SIMD2($0.world.x, -$0.world.z) }
        case .auto: points = Self.ownPlane(raw.map(\.world))
        case .matrix:
            // Row by row from the top; with no column count, each fixture is a row.
            points = raw.enumerated().map { i, p in
                if columns > 0 { return SIMD2(Double(i % columns), -Double(i / columns)) }
                return SIMD2(Double(p.k), -Double(p.fixture))
            }
        }
        let xs = points.map(\.x), ys = points.map(\.y)
        let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
        let size = max(maxX - minX, maxY - minY, 1e-6)
        let cx = (minX + maxX) / 2, cy = (minY + maxY) / 2
        return raw.enumerated().map { i, p in
            Pixel(fixtureID: p.id, cell: p.cell, u: 0.5 + (points[i].x - cx) / size, v: 0.5 + (points[i].y - cy) / size, order: i)
        }
    }

    /// Projects points on the plane they spread on most (principal axes), with "up" as up when the plane
    /// stands, and upstage as up when it lies flat; left stays left.
    static func ownPlane(_ points: [SIMD3<Double>]) -> [SIMD2<Double>] {
        let mean = points.reduce(.zero, +) / Double(points.count)
        var cov = simd_double3x3()
        for p in points {
            let d = p - mean
            cov += simd_double3x3(columns: (d * d.x, d * d.y, d * d.z))
        }
        func principal(_ m: simd_double3x3, start: SIMD3<Double>) -> (SIMD3<Double>, Double) {
            var v = simd_normalize(start)
            for _ in 0..<64 {
                let w = m * v
                let len = simd_length(w)
                guard len > 1e-12 else { return (v, 0) }
                v = w / len
            }
            return (v, simd_dot(v, m * v))
        }
        var (e1, l1) = principal(cov, start: SIMD3(1, 0.31, 0.17))
        let deflated = cov - l1 * simd_double3x3(columns: (e1 * e1.x, e1 * e1.y, e1 * e1.z))
        var guess = simd_cross(e1, SIMD3(0.27, 1, 0.13))
        if simd_length(guess) < 1e-6 { guess = simd_cross(e1, SIMD3(1, 0, 0)) }
        var (e2, l2) = principal(deflated, start: guess)
        if l1 < 1e-12 { return points.map { _ in .zero } }
        if l2 < 1e-12 * max(l1, 1) {
            // A line: put it across, and pick any perpendicular for v.
            e2 = simd_normalize(simd_cross(e1, abs(e1.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
        }
        // v is the more vertical axis (or, on a flat plane, the one pointing upstage).
        var u = e1, v = e2
        let vertical = abs(u.y) > abs(v.y) + 1e-9 || (abs(u.y) < 1e-6 && abs(v.y) < 1e-6 && abs(u.z) > abs(v.z))
        if vertical { swap(&u, &v) }
        if abs(v.y) > 1e-6 ? v.y < 0 : v.z > 0 { v = -v }
        if abs(u.x) > 1e-6 ? u.x < 0 : u.z > 0 { u = -u }
        return points.map { p in SIMD2(simd_dot(p - mean, u), simd_dot(p - mean, v)) }
    }

    // MARK: - Patterns

    /// Pattern value 0…1 for a pixel at cycle `t`.
    public func value(_ px: Pixel, count: Int, t: Double) -> Double {
        let a = angle * .pi / 180
        let along = (px.u - 0.5) * cos(a) + (px.v - 0.5) * sin(a) + 0.5
        let du = px.u - centerU, dv = px.v - centerV
        let r = sqrt(du * du + dv * dv)
        var x: Double
        switch pattern {
        case .bars:
            x = band(fract(along * scale - t))
        case .wipe:
            // A bar that fills and empties across the area.
            let head = fract(t) * 2
            x = head < 1 ? edge(head - along) : edge(along - (head - 1))
        case .wave:
            x = 0.5 + 0.5 * sin(2 * .pi * (along * scale - t))
        case .rings:
            x = band(fract(r * scale * 2 - t))
        case .spiral:
            let theta = atan2(dv, du) / (2 * .pi)
            x = band(fract(theta + r * scale - t))
        case .plasma:
            let s = scale * 2 * .pi
            let v1 = sin(px.u * s + t * 2 * .pi)
            let v2 = sin((px.v * s + t * 2 * .pi * 0.7) * 0.9)
            let v3 = sin((px.u + px.v) * s * 0.7 + t * 2 * .pi * 1.3)
            let v4 = sin(r * s * 1.4 - t * 2 * .pi)
            x = 0.5 + (v1 + v2 + v3 + v4) / 8
        case .noise:
            x = Self.noise(px.u * scale * 2, px.v * scale * 2, t)
        case .sparkle:
            // Each pixel picks, every slot, whether it flashes; the flash decays within the slot.
            let rate = 4.0
            let slotTime = t * rate + Self.hash(Double(px.order), 7) * 1.0
            let slot = slotTime.rounded(.down)
            let lit = Self.hash(Double(px.order), slot) < density
            x = lit ? pow(1 - fract(slotTime), 2 + softness * 6) : 0
        case .fire:
            // Rising flicker, hotter at the bottom.
            let n = Self.noise(px.u * scale * 3, along * scale * 2 - t * 2, t * 0.5)
            x = min(max(n * 1.5 - along * 0.9 + 0.15, 0), 1)
        case .checker:
            let cells = max(scale, 0.5)
            let parity = (Int((px.u * cells).rounded(.down)) + Int((px.v * cells).rounded(.down))) & 1
            let flip = Int(t.rounded(.down)) & 1
            x = Double(parity ^ flip)
        case .chase:
            let position = Double(px.order) / Double(max(count, 1))
            x = band(fract(position * scale - t))
        case .colorScroll:
            x = fract(along * scale - t)
        }
        return invert ? 1 - x : x
    }

    /// Lit inside `width` of each repetition, with soft edges.
    private func band(_ phase: Double) -> Double {
        let w = min(max(width, 0.01), 1)
        let soft = max(softness * w / 2, 1e-4)
        let inside = min(phase, w - phase)
        return smooth(inside / soft)
    }

    private func edge(_ d: Double) -> Double { smooth(d / max(softness * 0.3, 1e-4)) }

    private func smooth(_ x: Double) -> Double {
        let c = min(max(x, 0), 1)
        return c * c * (3 - 2 * c)
    }

    private func fract(_ x: Double) -> Double { x - x.rounded(.down) }

    static func hash(_ a: Double, _ b: Double) -> Double {
        let h = sin(a * 127.1 + b * 311.7) * 43758.5453
        return h - h.rounded(.down)
    }

    /// Smooth value noise in 3D, 0…1.
    static func noise(_ x: Double, _ y: Double, _ z: Double) -> Double {
        func h(_ i: Double, _ j: Double, _ k: Double) -> Double { hash(i + k * 57, j * 13 + k * 0.7) }
        let xi = x.rounded(.down), yi = y.rounded(.down), zi = z.rounded(.down)
        let fx = x - xi, fy = y - yi, fz = z - zi
        let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy), sz = fz * fz * (3 - 2 * fz)
        func layer(_ k: Double) -> Double {
            let a = h(xi, yi, k), b = h(xi + 1, yi, k), c = h(xi, yi + 1, k), d = h(xi + 1, yi + 1, k)
            return (a + (b - a) * sx) + ((c + (d - c) * sx) - (a + (b - a) * sx)) * sy
        }
        let l0 = layer(zi), l1 = layer(zi + 1)
        return l0 + (l1 - l0) * sz
    }

    // MARK: - Output

    /// Applies running effects to the composed fixtures.
    static func apply(_ effects: [PixelEffect], to output: inout [Fixture], time: Double, beats: Double) {
        var index: [UUID: Int] = [:]
        for (i, f) in output.enumerated() { index[f.id] = i }
        for effect in effects where effect.running {
            let pixels = effect.pixels(output)
            let t = effect.cycles(time: time, beats: beats)
            let k = min(max(effect.level, 0), 1)
            for px in pixels {
                guard let i = index[px.fixtureID] else { continue }
                let x = effect.value(px, count: pixels.count, t: t)
                var f = output[i]
                if effect.output != .dimmer {
                    let rgb = GradientStop.sample(effect.gradient, at: x)
                    if let cell = px.cell {
                        var c = f.state.cells[cell] ?? CellValues()
                        var mixed = c.values
                        Composer.setColor(rgb, on: &mixed, mode: f.mode)
                        for (kind, v) in mixed { c.values[kind] = (c.values[kind] ?? f.state[kind]) * (1 - k) + v * k }
                        f.state.cells[cell] = c
                    } else {
                        var mixed = f.state.values
                        Composer.setColor(rgb, on: &mixed, mode: f.mode)
                        for (kind, v) in mixed where kind.isColor { f.state[kind] = f.state[kind] * (1 - k) + v * k }
                    }
                }
                if effect.output != .color {
                    let level = 1 - k + k * x
                    if let cell = px.cell {
                        var c = f.state.cells[cell] ?? CellValues()
                        let hasMaster = zip(f.mode.channels, f.mode.cells).contains { $0.kind == .intensity && $1 == nil }
                        let base = c.values[.intensity] ?? (hasMaster ? 1 : f.state[.intensity])
                        c.values[.intensity] = min(max(base * level, 0), 1)
                        f.state.cells[cell] = c
                    } else {
                        f.state[.intensity] = f.state[.intensity] * level
                    }
                }
                output[i] = f
            }
        }
    }
}
