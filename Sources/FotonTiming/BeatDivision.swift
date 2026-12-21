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
