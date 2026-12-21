import Foundation

/// Shared by the host and renderer. A system date change cannot move a show.
public struct ShowClock: Sendable {
    private let origin = ContinuousClock.now
    public init() {}

    public var now: Double {
        let elapsed = origin.duration(to: .now).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    /// Hold effects after two seconds without input. Resume at the same phase.
    public static func elapsed(from reference: Double, to time: Double) -> Double {
        min(max(time - reference, 0), 2)
    }
}
