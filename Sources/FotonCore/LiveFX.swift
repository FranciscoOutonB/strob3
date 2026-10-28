import Foundation

/// A note length in a 4/4 bar, for tempo-synced effects.
public enum BeatDivision: Int, Codable, CaseIterable, Sendable {
    case bar = 1, half = 2, quarter = 4, eighth = 8, sixteenth = 16, thirtySecond = 32

    /// Length in beats (quarter notes).
    public var beats: Double { 4 / Double(rawValue) }

    public var label: String { self == .bar ? "1 compás" : "1/\(rawValue)" }

    /// `strobe 8` → eighth notes. Accepts the denominator (1, 2, 4, 8, 16, 32).
    public init?(denominator: Int) {
        self.init(rawValue: denominator)
    }
}

/// Momentary performance effects on top of everything else: strobe, blinder and a dimmer chase,
/// all locked to the beat clock.
public struct LiveFX: Equatable, Sendable {
    public var strobe: BeatDivision?
    /// Fraction of each strobe step the light is on.
    public var strobeDuty = 0.35
    public var blinder = false
    public var chase: BeatDivision?
    /// Order of the chase (empty = every fixture, in patch order).
    public var chaseFixtures: [UUID] = []

    public init() {}

    public var isActive: Bool { strobe != nil || blinder || chase != nil }

    /// 1 while the strobe is lit, 0 while dark.
    public static func gate(beats: Double, division: BeatDivision, duty: Double) -> Double {
        let step = beats / division.beats
        return step - step.rounded(.down) < duty ? 1 : 0
    }

    /// Index of the lit fixture in a chase of `count` fixtures.
    public static func chaseStep(beats: Double, division: BeatDivision, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let step = Int((beats / division.beats).rounded(.down))
        return ((step % count) + count) % count
    }

    /// Strobe speed for a build-up: none in the first half, then 1/4 → 1/8 → 1/16 → 1/32 towards the drop.
    public static func buildUpDivision(progress: Double) -> BeatDivision? {
        switch progress {
        case ..<0.5: nil
        case ..<0.75: .quarter
        case ..<0.875: .eighth
        case ..<0.96: .sixteenth
        default: .thirtySecond
        }
    }

    /// - Parameter blind: the full-white look of a fixture, for the blinder.
    public func apply(to fixtures: inout [Fixture], beats: Double, blind: (Fixture) -> FixtureState) {
        if let chase {
            let order = chaseFixtures.isEmpty ? fixtures.map(\.id) : chaseFixtures
            let members = Set(order)
            let lit = order.isEmpty ? nil : order[Self.chaseStep(beats: beats, division: chase, count: order.count)]
            for i in fixtures.indices where members.contains(fixtures[i].id) {
                fixtures[i].state[.intensity] = fixtures[i].id == lit ? 1 : 0
            }
        }
        if blinder {
            for i in fixtures.indices { fixtures[i].state = blind(fixtures[i]) }
        }
        if let strobe {
            let g = Self.gate(beats: beats, division: strobe, duty: strobeDuty)
            for i in fixtures.indices { fixtures[i].state[.intensity] *= g }
        }
    }
}
