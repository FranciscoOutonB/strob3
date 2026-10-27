import Foundation
import simd

public enum PhaserAttribute: String, Codable, CaseIterable, Sendable {
    case dimmer = "Dimmer"
    case hue = "Arcoíris"
    case pan = "Pan"
    case tilt = "Tilt"
    case zoom = "Zoom"
    case targetCircle = "Círculo en objetivo"

    /// Range and unit of the phaser's `size` for this attribute (nil when size isn't used).
    public var sizeRange: (range: ClosedRange<Double>, unit: String)? {
        switch self {
        // Above 100% the wave clips: dimmer pulses get shorter with longer gaps, zoom hits both ends.
        case .dimmer, .zoom: (0...2, "%")
        case .pan, .tilt: (0...180, "°")
        case .targetCircle: (0...6, "m")
        case .hue: nil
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
    /// Depth (dimmer/zoom 0…2, clipped above 1), amplitude in degrees (pan/tilt) or radius in meters (target circle).
    public var size: Double
    /// Phase spread from the first to the last fixture, in degrees. 0 = all together.
    public var spread: Double
    /// Mirrors the spread in N blocks (1 = no wings).
    public var wings: Int
    /// Flips the wave (1 − value); for the target circle it reverses the direction.
    public var invert = false
    public var running: Bool

    public init(name: String, fixtureIDs: [UUID], attribute: PhaserAttribute, form: PhaserForm? = nil,
                speed: Double? = nil, size: Double? = nil, spread: Double = 360, wings: Int = 1, running: Bool = true) {
        self.name = name
        self.fixtureIDs = fixtureIDs
        self.attribute = attribute
        self.form = form ?? (attribute == .hue ? .rampUp : .sine)
        self.speed = speed ?? (attribute == .hue ? 0.15 : 0.4)
        self.size = size ?? {
            switch attribute {
            case .dimmer, .zoom: 1
            case .pan, .tilt: 30
            case .targetCircle: 1.5
            case .hue: 1
            }
        }()
        self.spread = spread
        self.wings = wings
        self.running = running
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, fixtureIDs, attribute, form, speed, size, spread, wings, invert, running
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
        size = try c.decode(Double.self, forKey: .size)
        spread = try c.decode(Double.self, forKey: .spread)
        wings = try c.decode(Int.self, forKey: .wings)
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? false
        running = try c.decode(Bool.self, forKey: .running)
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

    public func phase(time: Double, index: Int, count: Int) -> Double {
        time * speed + phaseOffset(index: index, count: count)
    }
}

/// Builds what actually goes out: playback (cues) → programmer → aiming → phasers.
public enum Composer {
    /// - Parameters:
    ///   - previous: last output, used so aiming picks pan/tilt solutions close to where heads already are.
    public static func compose(base: [Fixture], programmer: Programmer, phasers: [Phaser], target: Vec3,
                               time: Double, previous: [UUID: FixtureState] = [:]) -> [Fixture] {
        var output = base.map { programmer.applied(to: $0) }
        var index: [UUID: Int] = [:]
        for (i, f) in output.enumerated() { index[f.id] = i }

        for i in output.indices where output[i].followsTarget {
            aim(&output[i], at: target, previous: previous[output[i].id])
        }

        for phaser in phasers where phaser.running {
            let members = phaser.fixtureIDs.filter { index[$0] != nil }
            for (n, id) in members.enumerated() {
                guard let i = index[id] else { continue }
                let phase = phaser.phase(time: time, index: n, count: members.count)
                apply(phaser, phase: phase, to: &output[i], target: target, previous: previous[id])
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
        let wave = p.wave(phase)
        switch p.attribute {
        case .dimmer:
            f.state[.intensity] = f.state[.intensity] * (1 - p.size + p.size * wave)
        case .zoom:
            f.state[.zoom] = f.state[.zoom] + (wave - 0.5) * p.size
        case .pan:
            guard f.profile.isMovingHead else { return }
            f.state.pan = clamp(f.state.pan + (wave - 0.5) * 2 * p.size, f.profile.panRange)
        case .tilt:
            guard f.profile.isMovingHead else { return }
            f.state.tilt = clamp(f.state.tilt + (wave - 0.5) * 2 * p.size, f.profile.tiltRange)
        case .hue:
            let (r, g, b) = hueToRGB(wave)
            f.state[.red] = r
            f.state[.green] = g
            f.state[.blue] = b
        case .targetCircle:
            guard f.profile.isMovingHead else { return }
            let angle = (p.invert ? -phase : phase) * 2 * .pi
            let point = Vec3(target.simd + SIMD3(cos(angle), 0, sin(angle)) * p.size)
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
