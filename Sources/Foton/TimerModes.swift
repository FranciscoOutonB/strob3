import Foundation

extension Timer {
    /// A repeating main-thread timer that also fires while the user drags a slider or scrolls
    /// (those put the run loop in event-tracking mode, where plain scheduled timers pause).
    @discardableResult
    static func commonModes(interval: TimeInterval, _ block: @escaping @Sendable (Timer) -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true, block: block)
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
