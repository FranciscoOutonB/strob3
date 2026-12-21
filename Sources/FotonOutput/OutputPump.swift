import Foundation
import FotonTiming
import os

public struct OutputStatistics: Sendable, Equatable {
    public private(set) var sent = 0
    public private(set) var repeated = 0
    public private(set) var failed = 0
    public private(set) var dropped = 0
    public fileprivate(set) var timing: FrameMetrics?
    private var lastSent: UInt64?

    public init() {}

    mutating func record(_ result: DMXOutput.Result, generation: UInt64) {
        switch result {
        case .idle: break
        case .failed: failed &+= 1
        case .dropped: dropped &+= 1
        case .sent:
            sent &+= 1
            if lastSent == generation { repeated &+= 1 }
            lastSent = generation
        }
    }
}

/// Sends DMX from its own high-priority thread at a fixed rate, whatever the UI is doing.
/// The engine only publishes its latest frame; the pump never waits for one. If the engine is late
/// (a heavy redraw, a modal dialog), the last frame is sent again, so the output never stops.
public final class OutputPump: @unchecked Sendable {
    private let output: any FrameOutput
    private let queue = DispatchQueue(label: "foton.dmx-output", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private let lock = OSAllocatedUnfairLock()
    private let clock = ShowClock()
    private var meter = FrameMeter(rate: 40)
    private var rate = 40.0
    private var wasActive = false
    private var frames: [Int: [UInt8]] = [:]
    private var settings = OutputSettings()
    private var errorText: String?
    private var generation: UInt64 = 0
    private var stats = OutputStatistics()

    private var handler: (@Sendable (String?) -> Void)?
    public var onError: (@Sendable (String?) -> Void)? {
        get { lock.withLock { handler } }
        set { lock.withLock { handler = newValue } }
    }

    public convenience init() { self.init(output: DMXOutput()) }
    init(output: any FrameOutput) { self.output = output }

    public func start(rate: Double) {
        guard timer == nil, rate.isFinite, rate > 0 else { return }
        self.rate = rate
        meter = FrameMeter(rate: rate)
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: 1 / rate, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.pump() }
        t.resume()
        timer = t
    }

    /// Called by the engine each frame; cheap and never blocks on the network.
    public func publish(_ frames: [Int: [UInt8]], settings: OutputSettings) {
        lock.lock()
        generation &+= 1
        self.frames = frames
        self.settings = settings
        lock.unlock()
    }

    /// Frames sent so far (for an activity light).
    public var framesSent: Int { statistics.sent }

    public var statistics: OutputStatistics {
        var snapshot = lock.withLock { stats }
        snapshot.timing = snapshot.timing?.current(at: clock.now)
        return snapshot
    }

    private func pump() {
        lock.lock()
        let frames = frames, settings = settings, generation = generation
        lock.unlock()
        let time = clock.now
        let result = output.send(frames: frames, settings: settings)
        if case .idle = result {
            if wasActive { meter = FrameMeter(rate: rate) }
            wasActive = false
        } else {
            wasActive = true
            meter.record(at: time, duration: clock.now - time, completed: result == .sent)
        }
        lock.lock()
        stats.record(result, generation: generation)
        stats.timing = meter.latest
        lock.unlock()
        if output.lastError != errorText {
            errorText = output.lastError
            onError?(errorText)
        }
    }
}
