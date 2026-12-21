import Foundation
import simd

public enum PhaserAttribute: String, Codable, CaseIterable, Sendable {
    case dimmer = "Dimmer"
    case hue = "Arcoíris"
    case pan = "Pan"
    case tilt = "Tilt"
    case zoom = "Zoom"
    case targetCircle = "Círculo en objetivo"
    /// Colors from a gradient spread across the fixtures (or cells), still or scrolling.
    case gradient = "Degradado"
    /// Pan and tilt together drawing a pattern (circle, figure 8, square…) around the current position.
    case movement = "Movimiento"

    /// Allowed values for the phaser's low/high ends.
    /// Dimmer is a factor of the current level: below 0% or above 100% the wave clips (shorter, punchier pulses).
    /// Zoom and pan/tilt are offsets from the current value; the target circle is a radius; hue is the color wheel.
    public var valueRange: ClosedRange<Double> {
        switch self {
        case .dimmer: -1...2
        case .zoom: -1...1
        case .pan, .tilt: -180...180
        case .targetCircle: 0...6
        case .hue: 0...1
        case .gradient: 0...1
        case .movement: 0...180
        }
    }

    /// Text for a low/high value.
    public func format(_ value: Double) -> String {
        switch self {
        case .dimmer, .zoom: "\(Int((value * 100).rounded()))%"
        case .pan, .tilt: "\(Int(value.rounded()))°"
        case .targetCircle: "\(value.formatted(.number.precision(.fractionLength(1)))) m"
        case .hue: "\(Int((value * 360).rounded()))°"
        case .gradient: "\(Int((value * 100).rounded()))%"
        case .movement: "\(Int(value.rounded()))°"
        }
    }

    /// Low/high equivalent to a single "size" (the model before ranges existed).
    func range(size: Double) -> (low: Double, high: Double) {
        switch self {
        case .dimmer: (1 - size, 1)
        case .zoom: (-size / 2, size / 2)
        case .pan, .tilt: (-size, size)
        case .targetCircle: (size, size)
        case .hue, .gradient: (0, 1)
        case .movement: (size, size * 0.6)
        }
    }

    public var needsMovingHead: Bool { self == .pan || self == .tilt || self == .targetCircle || self == .movement }

    /// Attributes a phaser can run cell by cell.
    public var worksPerCell: Bool {
        self == .dimmer || self == .tilt || self == .pan || self == .hue || self == .gradient || self == .movement
    }
}

/// One color of a gradient, at `position` 0…1.
public struct GradientStop: Codable, Hashable, Sendable {
    public var position: Double
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(_ position: Double, _ red: Double, _ green: Double, _ blue: Double) {
        self.position = position
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Ready-made gradients.
    public static let presets: [(name: String, stops: [GradientStop])] = [
        ("Atardecer", [GradientStop(0, 1, 0.1, 0), GradientStop(0.5, 1, 0.55, 0), GradientStop(1, 0.6, 0, 1)]),
        ("Fuego", [GradientStop(0, 1, 0, 0), GradientStop(0.6, 1, 0.45, 0), GradientStop(1, 1, 0.85, 0.2)]),
        ("Hielo", [GradientStop(0, 1, 1, 1), GradientStop(0.5, 0, 0.8, 1), GradientStop(1, 0, 0.1, 1)]),
        ("Océano", [GradientStop(0, 0, 0.2, 1), GradientStop(0.5, 0, 1, 0.7), GradientStop(1, 0, 0.2, 1)]),
        ("Neón", [GradientStop(0, 1, 0, 0.8), GradientStop(0.5, 0, 1, 1), GradientStop(1, 1, 0, 0.8)]),
        ("Arcoíris", [GradientStop(0, 1, 0, 0), GradientStop(0.17, 1, 1, 0), GradientStop(0.33, 0, 1, 0),
                      GradientStop(0.5, 0, 1, 1), GradientStop(0.67, 0, 0, 1), GradientStop(0.83, 1, 0, 1), GradientStop(1, 1, 0, 0)]),
        ("Rojo y blanco", [GradientStop(0, 1, 0, 0), GradientStop(0.5, 1, 1, 1), GradientStop(1, 1, 0, 0)]),
    ]

    /// Color at `t` (0…1) along `stops`.
    public static func sample(_ stops: [GradientStop], at t: Double) -> (Double, Double, Double) {
        let sorted = stops.sorted { $0.position < $1.position }
        guard let first = sorted.first, let last = sorted.last else { return (1, 1, 1) }
        let x = min(max(t, 0), 1)
        if x <= first.position { return (first.red, first.green, first.blue) }
        if x >= last.position { return (last.red, last.green, last.blue) }
        let i = sorted.lastIndex { $0.position <= x } ?? 0
        let a = sorted[i], b = sorted[min(i + 1, sorted.count - 1)]
        let k = b.position > a.position ? (x - a.position) / (b.position - a.position) : 0
        return (a.red + (b.red - a.red) * k, a.green + (b.green - a.green) * k, a.blue + (b.blue - a.blue) * k)
    }
}

/// Shapes a movement phaser draws with pan (x) and tilt (y).
public enum MovementPattern: String, Codable, CaseIterable, Sendable {
    case circle = "Círculo"
    case figure8 = "Ocho"
    case square = "Cuadrado"
    case triangle = "Triángulo"
    case diamond = "Rombo"
    case panSweep = "Barrido pan"
    case tiltSweep = "Barrido tilt"
    case wave = "Ola"
    case lissajous = "Lissajous"
    case ballyhoo = "Ballyhoo"

    /// Point on the pattern for a phase (one lap per cycle), each axis in −1…1.
    public func point(_ phase: Double) -> (x: Double, y: Double) {
        let p = phase - phase.rounded(.down)
        let a = p * 2 * .pi
        /// Walks a closed polygon at constant speed.
        func polygon(_ corners: [(Double, Double)]) -> (Double, Double) {
            let n = Double(corners.count)
            let t = p * n
            let i = Int(t) % corners.count
            let k = t - t.rounded(.down)
            let c0 = corners[i], c1 = corners[(i + 1) % corners.count]
            return (c0.0 + (c1.0 - c0.0) * k, c0.1 + (c1.1 - c0.1) * k)
        }
        let tri = p < 0.5 ? p * 4 - 1 : 3 - p * 4 // −1…1…−1
        switch self {
        case .circle: return (cos(a), sin(a))
        case .figure8: return (sin(a), sin(2 * a))
        case .square: return polygon([(-1, -1), (1, -1), (1, 1), (-1, 1)])
        case .triangle: return polygon([(0, 1), (1, -1), (-1, -1)])
        case .diamond: return polygon([(0, 1), (1, 0), (0, -1), (-1, 0)])
        case .panSweep: return (tri, 0)
        case .tiltSweep: return (0, tri)
        case .wave: return (tri, sin(4 * a))
        case .lissajous: return (sin(3 * a), sin(2 * a))
        case .ballyhoo: return (0.75 * sin(a) + 0.25 * sin(5 * a), 0.8 * sin(2 * a + 0.6) + 0.2 * cos(3 * a))
        }
    }
}

public enum PhaserForm: String, Codable, CaseIterable, Sendable {
    case sine = "Seno"
    case triangle = "Triángulo"
    case square = "Cuadrada"
    case rampUp = "Rampa ↑"
    case rampDown = "Rampa ↓"

    /// Wave value 0…1 for a phase 0…1.
    public func value(_ phase: Double) -> Double {
        let p = phase - phase.rounded(.down)
        switch self {
        case .sine: return 0.5 - 0.5 * cos(p * 2 * .pi)
        case .triangle: return p < 0.5 ? p * 2 : 2 - p * 2
        case .square: return p < 0.5 ? 1 : 0
        case .rampUp: return p
        case .rampDown: return 1 - p
        }
    }
}

/// A running effect on one attribute, with phase spread across an ordered set of fixtures.
public struct Phaser: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var fixtureIDs: [UUID]
    public var attribute: PhaserAttribute
    public var form: PhaserForm
    /// Cycles per second.
    public var speed: Double
    /// The wave goes from `low` (wave 0) to `high` (wave 1). See `PhaserAttribute.valueRange` for units.
    public var low: Double
    public var high: Double
    /// Phase spread from the first to the last fixture, in degrees. 0 = all together.
    public var spread: Double
    /// Mirrors the spread in N blocks (1 = no wings).
    public var wings: Int
    /// Flips the wave (1 − value); for the target circle it reverses the direction.
    public var invert = false
    /// Marker the target circle goes around (main marker if nil).
    public var marker: UUID?
    /// Follow the show tempo instead of `speed`: one cycle every `beatsPerCycle` beats.
    public var bpmSync = false
    public var beatsPerCycle = 4.0
    /// Spread across every subfixture (cell) of each fixture, in order, instead of whole fixtures.
    public var perCell = false
    /// Colors for a gradient phaser.
    public var gradient: [GradientStop] = GradientStop.presets[0].stops
    /// Shape for a movement phaser; `low` is the pan size and `high` the tilt size (degrees each way).
    public var pattern: MovementPattern = .circle
    public var running: Bool

    public init(name: String, fixtureIDs: [UUID], attribute: PhaserAttribute, form: PhaserForm? = nil,
                speed: Double? = nil, size: Double? = nil, range: ClosedRange<Double>? = nil,
                spread: Double = 360, wings: Int = 1, running: Bool = true) {
        self.name = name
        self.fixtureIDs = fixtureIDs
        self.attribute = attribute
        self.form = form ?? (attribute == .hue || attribute == .gradient ? .rampUp : .sine)
        self.speed = speed ?? (attribute == .hue ? 0.15 : attribute == .gradient ? 0.1 : attribute == .movement ? 0.25 : 0.4)
        let size = size ?? {
            switch attribute {
            case .dimmer, .zoom: 1
            case .pan, .tilt: 30
            case .targetCircle: 1.5
            case .hue, .gradient: 1
            case .movement: 30
            }
        }()
        let r = range.map { ($0.lowerBound, $0.upperBound) } ?? attribute.range(size: size)
        self.low = r.0
        self.high = r.1
        self.spread = spread
        self.wings = wings
        self.running = running
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, fixtureIDs, attribute, form, speed, low, high, spread, wings, invert, marker, bpmSync, beatsPerCycle, perCell, running
        case gradient, pattern
        case size // legacy single size
    }

    /// `invert` may be missing in shows saved before it existed.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        fixtureIDs = try c.decode([UUID].self, forKey: .fixtureIDs)
        attribute = try c.decode(PhaserAttribute.self, forKey: .attribute)
        form = try c.decode(PhaserForm.self, forKey: .form)
        speed = try c.decode(Double.self, forKey: .speed)
        if let low = try c.decodeIfPresent(Double.self, forKey: .low), let high = try c.decodeIfPresent(Double.self, forKey: .high) {
            self.low = low
            self.high = high
        } else {
            (low, high) = attribute.range(size: try c.decodeIfPresent(Double.self, forKey: .size) ?? 1)
        }
        spread = try c.decode(Double.self, forKey: .spread)
        wings = try c.decode(Int.self, forKey: .wings)
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? false
        marker = try c.decodeIfPresent(UUID.self, forKey: .marker)
        bpmSync = try c.decodeIfPresent(Bool.self, forKey: .bpmSync) ?? false
        beatsPerCycle = try c.decodeIfPresent(Double.self, forKey: .beatsPerCycle) ?? 4
        perCell = try c.decodeIfPresent(Bool.self, forKey: .perCell) ?? false
        gradient = try c.decodeIfPresent([GradientStop].self, forKey: .gradient) ?? GradientStop.presets[0].stops
        pattern = try c.decodeIfPresent(MovementPattern.self, forKey: .pattern) ?? .circle
        running = try c.decode(Bool.self, forKey: .running)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(fixtureIDs, forKey: .fixtureIDs)
        try c.encode(attribute, forKey: .attribute)
        try c.encode(form, forKey: .form)
        try c.encode(speed, forKey: .speed)
        try c.encode(low, forKey: .low)
        try c.encode(high, forKey: .high)
        try c.encode(spread, forKey: .spread)
        try c.encode(wings, forKey: .wings)
        try c.encode(invert, forKey: .invert)
        try c.encodeIfPresent(marker, forKey: .marker)
        try c.encode(bpmSync, forKey: .bpmSync)
        try c.encode(beatsPerCycle, forKey: .beatsPerCycle)
        try c.encode(perCell, forKey: .perCell)
        if attribute == .gradient { try c.encode(gradient, forKey: .gradient) }
        if attribute == .movement { try c.encode(pattern, forKey: .pattern) }
        try c.encode(running, forKey: .running)
    }

    /// Switches what the phaser drives, resetting form, speed and range to that attribute's defaults
    /// (keeps fixtures, spread, wings, timing mode and on/off).
    public mutating func change(attribute: PhaserAttribute) {
        guard attribute != self.attribute else { return }
        var fresh = Phaser(name: name, fixtureIDs: fixtureIDs, attribute: attribute, spread: spread, wings: wings, running: running)
        fresh.id = id
        fresh.bpmSync = bpmSync
        fresh.beatsPerCycle = beatsPerCycle
        fresh.perCell = perCell && attribute.worksPerCell
        fresh.marker = marker
        self = fresh
    }

    /// Gradient color at `phase`; the wave form decides how it travels (ramp = scroll, triangle/sine = back and forth).
    public func color(_ phase: Double) -> (Double, Double, Double) {
        GradientStop.sample(gradient, at: wave(phase))
    }

    /// Pan/tilt offsets (degrees) on the pattern at `phase`.
    public func movement(_ phase: Double) -> (pan: Double, tilt: Double) {
        let pt = pattern.point(invert ? -phase : phase)
        return (pt.x * low, pt.y * high)
    }

    /// The phaser with its size scaled by `size` (0…1), e.g. from audio. Ranges shrink towards `low`;
    /// a movement shrinks both pan and tilt.
    public func scaled(size: Double) -> Phaser {
        var p = self
        if attribute == .movement {
            p.low *= size
            p.high *= size
        } else {
            p.high = low + (high - low) * size
        }
        return p
    }

    /// Value between `low` and `high` at `phase`.
    public func value(_ phase: Double) -> Double {
        low + (high - low) * wave(phase)
    }

    /// Wave value 0…1 at `phase`, after inversion.
    public func wave(_ phase: Double) -> Double {
        let v = form.value(phase)
        return invert ? 1 - v : v
    }

    /// Phase offset (0…1) of the fixture at `index` in `count`, honouring wings.
    public func phaseOffset(index: Int, count: Int) -> Double {
        guard count > 1 else { return 0 }
        let w = max(1, min(wings, count))
        let block = Int((Double(count) / Double(w)).rounded(.up))
        let wing = index / block
        var local = index % block
        if wing % 2 == 1 { local = block - 1 - local }
        return spread / 360 * Double(local) / Double(block)
    }

    /// - Parameters:
    ///   - time: effect clock in seconds (already scaled by the speed master).
    ///   - beats: beat clock, for tempo-synced phasers.
    public func phase(time: Double, beats: Double = 0, index: Int, count: Int) -> Double {
        let cycles = bpmSync ? beats / max(beatsPerCycle, 0.25) : time * speed
        return cycles + phaseOffset(index: index, count: count)
    }
}

/// Builds what actually goes out: playback (cues) → programmer → aiming → follow effects → phasers → pixel patterns.
public enum Composer {
    /// - Parameters:
    ///   - previous: last output, used so aiming picks pan/tilt solutions close to where heads already are.
    ///   - markers: current position of every marker.
    public static func compose(base: [Fixture], programmer: Programmer, presets: [UUID: Preset] = [:],
                               phasers: [Phaser], follows: [FollowEffect] = [], patterns: [PixelEffect] = [],
                               markers: [UUID: Vec3],
                               time: Double, beats: Double = 0, previous: [UUID: FixtureState] = [:]) -> [Fixture] {
        var output = programmer.isEmpty ? base : base.map { programmer.applied(to: $0, presets: presets) }
        var index: [UUID: Int] = [:]
        index.reserveCapacity(output.count)
        for (i, f) in output.enumerated() { index[f.id] = i }

        for i in output.indices {
            guard let id = output[i].follow.markerID, let point = markers[id] else { continue }
            aim(&output[i], at: point, previous: previous[output[i].id])
        }
        FollowEffect.apply(follows, to: &output, markers: markers, time: time, previous: previous)

        for phaser in phasers where phaser.running {
            let fixtures = phaser.fixtureIDs.filter { index[$0] != nil }
            // Members: whole fixtures, or every cell of each fixture in order (cell 1…n of the first, then the next…).
            var members: [(id: UUID, cell: Int?)] = []
            for id in fixtures {
                let cells = phaser.perCell ? output[index[id]!].mode.cellCount : 0
                if cells > 1 && phaser.attribute.worksPerCell {
                    members += (1...cells).map { (id, $0) }
                } else {
                    members.append((id, nil))
                }
            }
            let center = markers[phaser.marker ?? Marker.mainID] ?? markers.values.first ?? .zero
            for (n, member) in members.enumerated() {
                guard let i = index[member.id] else { continue }
                let phase = phaser.phase(time: time, beats: beats, index: n, count: members.count)
                if let cell = member.cell {
                    applyToCell(phaser, phase: phase, to: &output[i], cell: cell)
                } else {
                    apply(phaser, phase: phase, to: &output[i], target: center, previous: previous[member.id])
                }
            }
        }
        PixelEffect.apply(patterns, to: &output, time: time, beats: beats)
        return output
    }

    static func aim(_ fixture: inout Fixture, at point: Vec3, previous: FixtureState?) {
        if let previous {
            fixture.state.pan = previous.pan
            fixture.state.tilt = previous.tilt
        }
        if let angles = Spatial.aim(fixture, at: point) {
            fixture.state.pan = angles.pan
            fixture.state.tilt = angles.tilt
        }
    }

    static func apply(_ p: Phaser, phase: Double, to f: inout Fixture, target: Vec3, previous: FixtureState?) {
        let v = p.value(phase)
        switch p.attribute {
        case .dimmer:
            f.state[.intensity] = f.state[.intensity] * v
        case .zoom:
            f.state[.zoom] = f.state[.zoom] + v
        case .pan:
            guard f.profile.isMovingHead else { return }
            f.state.pan = clamp(f.state.pan + v, f.profile.panRange)
        case .tilt:
            guard f.profile.isMovingHead else { return }
            f.state.tilt = clamp(f.state.tilt + v, f.profile.tiltRange)
        case .hue:
            let (r, g, b) = hueToRGB(v)
            f.state[.red] = r
            f.state[.green] = g
            f.state[.blue] = b
        case .gradient:
            setColor(p.color(phase), on: &f.state.values, mode: f.mode)
        case .movement:
            guard f.profile.isMovingHead else { return }
            let m = p.movement(phase)
            if f.profile.panRange > 0 { f.state.pan = clamp(f.state.pan + m.pan, f.profile.panRange) }
            f.state.tilt = clamp(f.state.tilt + m.tilt, f.profile.tiltRange)
        case .targetCircle:
            guard f.profile.isMovingHead else { return }
            // The wave drives the radius (low = high gives a plain circle); the phase drives the angle.
            let angle = (p.invert ? -phase : phase) * 2 * .pi
            let radius = p.low + (p.high - p.low) * p.form.value(phase)
            let point = Vec3(target.simd + SIMD3(cos(angle), 0, sin(angle)) * radius)
            aim(&f, at: point, previous: previous)
        }
    }

    /// A phaser on one subfixture: dimmer, tilt, pan or color of that cell.
    static func applyToCell(_ p: Phaser, phase: Double, to f: inout Fixture, cell n: Int) {
        let v = p.value(phase)
        var cell = f.state.cells[n] ?? CellValues()
        switch p.attribute {
        case .dimmer:
            let hasMaster = zip(f.mode.channels, f.mode.cells).contains { $0.kind == .intensity && $1 == nil }
            let base = cell.values[.intensity] ?? (hasMaster ? 1 : f.state[.intensity])
            cell.values[.intensity] = min(max(base * v, 0), 1)
        case .tilt:
            cell.tilt = clamp((cell.tilt ?? f.state.tilt) + v, f.profile.tiltRange)
        case .pan:
            cell.pan = clamp((cell.pan ?? f.state.pan) + v, f.profile.panRange)
        case .hue:
            let (r, g, b) = hueToRGB(v)
            cell.values[.red] = r
            cell.values[.green] = g
            cell.values[.blue] = b
        case .gradient:
            setColor(p.color(phase), on: &cell.values, mode: f.mode)
        case .movement:
            let m = p.movement(phase)
            let kinds = f.mode.cellKinds
            if kinds.contains(.tilt) { cell.tilt = clamp((cell.tilt ?? f.state.tilt) + m.tilt, f.profile.tiltRange) }
            if kinds.contains(.pan) { cell.pan = clamp((cell.pan ?? f.state.pan) + m.pan, f.profile.panRange) }
        case .zoom, .targetCircle:
            break
        }
        f.state.cells[n] = cell
    }

    /// Writes an RGB color; with a white emitter the common part goes to white (cleaner pastels).
    static func setColor(_ rgb: (Double, Double, Double), on values: inout [ChannelKind: Double], mode: FixtureMode) {
        var (r, g, b) = rgb
        if mode.has(.white) || mode.cellKinds.contains(.white) {
            let w = min(r, g, b)
            values[.white] = w
            r -= w; g -= w; b -= w
        }
        values[.red] = r
        values[.green] = g
        values[.blue] = b
    }

    static func clamp(_ degrees: Double, _ range: Double) -> Double {
        min(max(degrees, -range / 2), range / 2)
    }

    /// Fully saturated color for hue 0…1.
    static func hueToRGB(_ h: Double) -> (Double, Double, Double) {
        let x = (h - h.rounded(.down)) * 6
        func channel(_ offset: Double) -> Double {
            let k = (offset + x).truncatingRemainder(dividingBy: 6)
            return 1 - max(0, min(k, 4 - k, 1))
        }
        return (channel(5), channel(3), channel(1))
    }
}
