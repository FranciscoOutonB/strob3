import Foundation
import simd

public enum PhaserAttribute: String, Codable, CaseIterable, Sendable {
    case dimmer = "Dimmer"
    case hue = "Arcoíris"
    case pan = "Pan"
    case tilt = "Tilt"
    case zoom = "Zoom"
    case targetCircle = "Círculo en objetivo"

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
        }
    }

    /// Text for a low/high value.
    public func format(_ value: Double) -> String {
        switch self {
        case .dimmer, .zoom: "\(Int((value * 100).rounded()))%"
        case .pan, .tilt: "\(Int(value.rounded()))°"
        case .targetCircle: "\(value.formatted(.number.precision(.fractionLength(1)))) m"
        case .hue: "\(Int((value * 360).rounded()))°"
        }
    }

    /// Low/high equivalent to a single "size" (the model before ranges existed).
    func range(size: Double) -> (low: Double, high: Double) {
        switch self {
        case .dimmer: (1 - size, 1)
        case .zoom: (-size / 2, size / 2)
        case .pan, .tilt: (-size, size)
        case .targetCircle: (size, size)
        case .hue: (0, 1)
        }
    }

    public var needsMovingHead: Bool { self == .pan || self == .tilt || self == .targetCircle }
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
    public var running: Bool

    public init(name: String, fixtureIDs: [UUID], attribute: PhaserAttribute, form: PhaserForm? = nil,
                speed: Double? = nil, size: Double? = nil, range: ClosedRange<Double>? = nil,
                spread: Double = 360, wings: Int = 1, running: Bool = true) {
        self.name = name
        self.fixtureIDs = fixtureIDs
        self.attribute = attribute
        self.form = form ?? (attribute == .hue ? .rampUp : .sine)
        self.speed = speed ?? (attribute == .hue ? 0.15 : 0.4)
        let size = size ?? {
            switch attribute {
            case .dimmer, .zoom: 1
            case .pan, .tilt: 30
            case .targetCircle: 1.5
            case .hue: 1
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
        case id, name, fixtureIDs, attribute, form, speed, low, high, spread, wings, invert, marker, bpmSync, beatsPerCycle, running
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
        try c.encode(running, forKey: .running)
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

/// Builds what actually goes out: playback (cues) → programmer → aiming → phasers.
public enum Composer {
    /// - Parameters:
    ///   - previous: last output, used so aiming picks pan/tilt solutions close to where heads already are.
    ///   - markers: current position of every marker.
    public static func compose(base: [Fixture], programmer: Programmer, presets: [UUID: Preset] = [:],
                               phasers: [Phaser], markers: [UUID: Vec3],
                               time: Double, beats: Double = 0, previous: [UUID: FixtureState] = [:]) -> [Fixture] {
        var output = base.map { programmer.applied(to: $0, presets: presets) }
        var index: [UUID: Int] = [:]
        for (i, f) in output.enumerated() { index[f.id] = i }

        for i in output.indices {
            guard let id = output[i].follow.markerID, let point = markers[id] else { continue }
            aim(&output[i], at: point, previous: previous[output[i].id])
        }

        for phaser in phasers where phaser.running {
            let members = phaser.fixtureIDs.filter { index[$0] != nil }
            for (n, id) in members.enumerated() {
                guard let i = index[id] else { continue }
                let phase = phaser.phase(time: time, beats: beats, index: n, count: members.count)
                let center = markers[phaser.marker ?? Marker.mainID] ?? markers.values.first ?? .zero
                apply(phaser, phase: phase, to: &output[i], target: center, previous: previous[id])
            }
        }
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
        case .targetCircle:
            guard f.profile.isMovingHead else { return }
            // The wave drives the radius (low = high gives a plain circle); the phase drives the angle.
            let angle = (p.invert ? -phase : phase) * 2 * .pi
            let radius = p.low + (p.high - p.low) * p.form.value(phase)
            let point = Vec3(target.simd + SIMD3(cos(angle), 0, sin(angle)) * radius)
            aim(&f, at: point, previous: previous)
        }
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
