import Foundation

/// What a cue stores for one fixture.
public struct CueEntry: Codable, Hashable, Sendable {
    public var fixtureID: UUID
    public var state: FixtureState
    public var followsTarget: Bool

    public init(fixtureID: UUID, state: FixtureState, followsTarget: Bool) {
        self.fixtureID = fixtureID
        self.state = state
        self.followsTarget = followsTarget
    }
}

/// Spatial target and effect, so a cue can also move the target or start an effect.
public struct SpatialSnapshot: Codable, Hashable, Sendable {
    public var center: Vec3
    public var effect: TargetEffect
    public var radius: Double
    public var speed: Double

    public init(center: Vec3, effect: TargetEffect, radius: Double, speed: Double) {
        self.center = center
        self.effect = effect
        self.radius = radius
        self.speed = speed
    }

    public func interpolated(to other: SpatialSnapshot, _ t: Double) -> SpatialSnapshot {
        SpatialSnapshot(center: Vec3(center.simd + (other.center.simd - center.simd) * t),
                        effect: t > 0 ? other.effect : effect,
                        radius: lerp(radius, other.radius, t),
                        speed: lerp(speed, other.speed, t))
    }
}

/// A recorded look. A cue with every fixture plus spatial data is a full cue;
/// one with only some fixtures and no spatial data works as a preset that only touches those fixtures.
public struct Cue: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    /// Fade time in seconds.
    public var fadeTime: Double
    public var entries: [CueEntry]
    public var spatial: SpatialSnapshot?
    /// Phasers running when the cue was recorded (full cues only). Firing the cue runs exactly these.
    public var phasers: [UUID]?

    public init(name: String, fadeTime: Double = 2, entries: [CueEntry], spatial: SpatialSnapshot? = nil, phasers: [UUID]? = nil) {
        self.name = name
        self.fadeTime = fadeTime
        self.entries = entries
        self.spatial = spatial
        self.phasers = phasers
    }

    public var isPreset: Bool { spatial == nil }

    /// Snapshot of `fixtures` (all of them, or only `only` if given).
    public static func record(name: String, fadeTime: Double, fixtures: [Fixture], only: Set<UUID>? = nil,
                              spatial: SpatialSnapshot?, phasers: [UUID]? = nil) -> Cue {
        let entries = fixtures
            .filter { only?.contains($0.id) ?? true }
            .map { CueEntry(fixtureID: $0.id, state: $0.state, followsTarget: $0.followsTarget) }
        return Cue(name: name, fadeTime: fadeTime, entries: entries, spatial: spatial, phasers: phasers)
    }
}

extension FixtureState {
    /// Linear blend towards `other`. Continuous values and pan/tilt fade;
    /// raw channels (gobos, wheels, shutter…) snap to the target as soon as the fade starts.
    public func interpolated(to other: FixtureState, _ t: Double) -> FixtureState {
        var result = self
        for key in Set(values.keys).union(other.values.keys) {
            let a = values[key] ?? other.values[key] ?? 0
            let b = other.values[key] ?? a
            result.values[key] = lerp(a, b, t)
        }
        result.pan = lerp(pan, other.pan, t)
        result.tilt = lerp(tilt, other.tilt, t)
        if t > 0 { result.raw.merge(other.raw) { _, new in new } }
        return result
    }
}

/// A cue transition in progress. It remembers where every fixture started so the fade is stable.
public struct CueFade: Sendable {
    public let cue: Cue
    private let from: [UUID: FixtureState]
    private let fromSpatial: SpatialSnapshot

    public init(cue: Cue, fixtures: [Fixture], spatial: SpatialSnapshot) {
        self.cue = cue
        let ids = Set(cue.entries.map(\.fixtureID))
        from = Dictionary(uniqueKeysWithValues: fixtures.filter { ids.contains($0.id) }.map { ($0.id, $0.state) })
        fromSpatial = spatial
    }

    /// Fade progress (0…1) after `elapsed` seconds, with ease-in-out.
    public func progress(elapsed: Double) -> Double {
        guard cue.fadeTime > 0 else { return 1 }
        let x = min(max(elapsed / cue.fadeTime, 0), 1)
        return x * x * (3 - 2 * x)
    }

    /// Writes the blended states into `fixtures` and returns the blended spatial snapshot (if the cue has one).
    public func apply(progress t: Double, to fixtures: inout [Fixture]) -> SpatialSnapshot? {
        let entries = Dictionary(cue.entries.map { ($0.fixtureID, $0) }, uniquingKeysWith: { _, last in last })
        for i in fixtures.indices {
            guard let entry = entries[fixtures[i].id], let start = from[fixtures[i].id] else { continue }
            fixtures[i].state = start.interpolated(to: entry.state, t)
            fixtures[i].followsTarget = entry.followsTarget
        }
        return cue.spatial.map { fromSpatial.interpolated(to: $0, t) }
    }
}

@inline(__always) func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
