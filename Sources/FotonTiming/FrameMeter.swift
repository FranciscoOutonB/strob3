/// Measurements over the last complete window, in local monotonic time.
public struct FrameMetrics: Equatable, Sendable {
    package let measuredAt: Double
    public let hz: Double
    public let meanMS: Double
    public let peakMS: Double
    public let peakJitterMS: Double?
    public let load: Double

    /// Do not present a frozen worker's last good window as live data.
    package func current(at time: Double) -> FrameMetrics? {
        time - measuredAt < 2 ? self : nil
    }
}

/// Single writer. No frame history, allocation or UI callbacks on the hot path.
package struct FrameMeter {
    private let period: Double
    private var start: Double?
    private var previous: Double?
    private var count = 0
    private var total = 0.0
    private var peak = 0.0
    private var jitter: Double?
    package private(set) var latest: FrameMetrics?

    package init(rate: Double) {
        period = 1 / rate
    }

    package mutating func record(at time: Double, duration: Double, completed: Bool = true) {
        guard let origin = start else {
            start = time
            if completed { previous = time }
            return
        }
        if completed {
            if let previous {
                jitter = max(jitter ?? 0, abs(time - previous - period))
            }
            previous = time
            count += 1
            total += duration
            peak = max(peak, duration)
        }
        let elapsed = time - origin
        guard elapsed >= 1 else { return }
        let mean = total / Double(max(count, 1))
        latest = FrameMetrics(measuredAt: time, hz: Double(count) / elapsed, meanMS: mean * 1000,
                              peakMS: peak * 1000, peakJitterMS: jitter.map { $0 * 1000 },
                              load: mean / period)
        start = time
        count = 0
        total = 0
        peak = 0
        jitter = nil
    }
}
