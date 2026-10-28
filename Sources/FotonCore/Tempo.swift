import Foundation

/// Tap tempo: averages the last few intervals; a long pause starts over.
public struct TapTempo: Sendable {
    private var taps: [Double] = []
    public static let resetAfter = 2.5
    public static let range = 20.0...300.0

    public init() {}

    /// Registers a tap at `time` (seconds) and returns the new BPM once there are two taps.
    public mutating func tap(at time: Double) -> Double? {
        if let last = taps.last, time - last > Self.resetAfter { taps = [] }
        taps.append(time)
        taps = Array(taps.suffix(5))
        guard taps.count >= 2 else { return nil }
        let intervals = zip(taps.dropFirst(), taps).map { $0 - $1 }
        let average = intervals.reduce(0, +) / Double(intervals.count)
        guard average > 0 else { return nil }
        return min(max(60 / average, Self.range.lowerBound), Self.range.upperBound)
    }
}

/// Effect clocks: seconds and beats both advance with the speed master, so moving the master
/// or the BPM changes the rate smoothly instead of jumping the phase.
public struct EffectClock: Sendable {
    public private(set) var seconds = 0.0
    public private(set) var beats = 0.0

    public init() {}

    public mutating func advance(by dt: Double, speed: Double, bpm: Double) {
        seconds += dt * speed
        beats += dt * speed * bpm / 60
    }

    /// Snaps the beat clock to the nearest beat (on a tap, so effects land on the music).
    public mutating func alignBeat() {
        beats = beats.rounded()
    }

    /// Snaps to the nearest beat that sits at `beatInBar` (1–4) of a 4/4 bar, so bar-long effects start on the one.
    public mutating func align(toBeatInBar beatInBar: Int) {
        guard (1...4).contains(beatInBar) else { return alignBeat() }
        let target = Double(beatInBar - 1)
        let base = (beats / 4).rounded(.down) * 4 + target
        beats = [base - 4, base, base + 4].min { abs($0 - beats) < abs($1 - beats) } ?? base
    }
}
