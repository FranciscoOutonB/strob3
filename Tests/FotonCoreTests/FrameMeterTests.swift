import Testing
import FotonTiming
@testable import FotonOutput
import FotonCore

@Suite struct FrameMeterTests {
    @Test func measuresRenderCostAgainstFrameBudget() throws {
        var meter = FrameMeter(rate: 40)
        meter.record(at: 0, duration: 0)
        for i in 1...40 {
            meter.record(at: Double(i) / 40, duration: i == 1 ? 0.044 : 0.004)
        }
        let sample = try #require(meter.latest)
        #expect(sample.hz == 40)
        #expect(abs(sample.meanMS - 5) < 0.0001)
        #expect(abs(sample.load - 0.2) < 0.0001)
        #expect(sample.peakMS == 44)
        let jitter = try #require(sample.peakJitterMS)
        #expect(jitter < 0.0001)
        #expect(sample.current(at: 1.5) != nil)
        #expect(sample.current(at: 3) == nil)
    }

    @Test func missedTransmissionAndWindowBoundary() throws {
        var meter = FrameMeter(rate: 40)
        for i in 0...80 {
            meter.record(at: Double(i) / 40, duration: 0.001, completed: i != 41)
        }
        let sample = try #require(meter.latest)
        #expect(sample.hz == 39)
        let jitter = try #require(sample.peakJitterMS)
        #expect(abs(jitter - 25) < 0.0001)
        for i in 81...120 { meter.record(at: Double(i) / 40, duration: 0, completed: false) }
        #expect(meter.latest?.hz == 0)
        #expect(meter.latest?.peakJitterMS == nil)
    }

    @Test func overloadedRenderReportsMoreThanOneBudget() throws {
        var meter = FrameMeter(rate: 40)
        for i in 0...20 { meter.record(at: Double(i) / 20, duration: 0.04) }
        let sample = try #require(meter.latest)
        #expect(sample.hz == 20)
        #expect(abs(sample.load - 1.6) < 0.0001)
        #expect(abs(sample.meanMS - 40) < 0.0001)
    }

    @Test func liveRenderAndOutputPublishMetricsIndependently() async throws {
        struct Sink: FrameOutput {
            var lastError: String? { nil }
            func send(frames: [Int: [UInt8]], settings: OutputSettings) -> DMXOutput.Result {
                settings.enabled ? .sent : .idle
            }
        }
        let pump = OutputPump(output: Sink())
        let engine = LightEngine(pump: pump, clock: ShowClock())
        var input = EngineInput()
        input.output.enabled = true
        input.fixtures = SampleShow.make().fixtures
        engine.publish(input)
        engine.start(rate: 40)
        pump.start(rate: 40)
        let deadline = ContinuousClock.now + .seconds(5)
        while (engine.performance == nil || pump.statistics.timing == nil) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let render = try #require(engine.performance)
        let output = try #require(pump.statistics.timing)
        #expect(render.hz > 0)
        #expect(render.meanMS > 0)
        #expect(output.hz > 0)
        let sent = pump.framesSent
        input.output.enabled = false
        engine.publish(input)
        while pump.statistics.timing != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(pump.statistics.timing == nil)
        #expect(pump.framesSent >= sent)
    }
}
