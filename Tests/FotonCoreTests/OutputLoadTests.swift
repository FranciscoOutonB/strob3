import Foundation
import Testing
import os
@testable import FotonCore
@testable import FotonOutput

/// Opt-in only. Simulates a receiver in memory, never opens an output socket.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["FOTON_LOAD_TEST"] == "1"))
struct OutputLoadTests {
    final class Receiver: FrameOutput, Sendable {
        struct Capture: Sendable {
            var times: [Double] = []
            var levels: [UInt8] = []
        }
        let clock = ShowClock()
        let capture = OSAllocatedUnfairLock(initialState: Capture())
        var lastError: String? { nil }

        func send(frames: [Int: [UInt8]], settings: OutputSettings) -> DMXOutput.Result {
            guard let first = frames[1] else { return .idle }
            let time = clock.now
            for (universe, bytes) in frames {
                let packet = DMXPacket.artDmx(universe: universe - 1, sequence: 1, data: bytes)
                guard packet.count == 530, packet.last == bytes.last else { return .failed }
            }
            capture.withLock {
                $0.times.append(time)
                $0.levels.append(first[5])
            }
            return .sent
        }
    }

    fileprivate func rig(_ count: Int) -> EngineInput {
        var input = EngineInput()
        for i in 0..<count {
            var fixture = Fixture(name: "Spot \(i)", profile: BuiltInLibrary.movingSpot,
                                  universe: i / 32 + 1, address: i % 32 * 16 + 1)
            fixture.state[.intensity] = 1
            input.fixtures.append(fixture)
        }
        let ids = input.fixtures.map(\.id)
        input.phasers = [Phaser(name: "Wave", fixtureIDs: ids, attribute: .dimmer),
                         Phaser(name: "Circle", fixtureIDs: ids, attribute: .movement)]
        return input
    }

    @Test func renderAndContinuity() throws {
        for count in [100, 500, 1000] {
            let receiver = Receiver()
            let pump = OutputPump(output: receiver)
            let clock = ShowClock()
            let engine = LightEngine(pump: pump, clock: clock)
            var input = rig(count)
            engine.publish(input)
            for _ in 0..<10 { engine.step() }
            var costs: [Double] = []
            for i in 0..<200 {
                input.refTime = clock.now
                input.seconds = Double(i) / 40
                input.beats = input.seconds * 2
                engine.publish(input)
                let start = clock.now
                engine.step()
                costs.append((clock.now - start) * 1000)
            }
            costs.sort()
            let universes = engine.latest.frames.count
            #expect(universes == (count + 31) / 32)
            print(String(format: "LOAD fixtures=%d universes=%d median=%.3fms p95=%.3fms peak=%.3fms over25=%d/200",
                         count, universes, costs[99], costs[189], costs[199], costs.filter { $0 > 25 }.count))
        }

        let receiver = Receiver()
        let pump = OutputPump(output: receiver)
        let clock = ShowClock()
        let engine = LightEngine(pump: pump, clock: clock)
        var input = rig(1000)
        engine.publish(input)
        engine.step()
        pump.start(rate: 40)
        // Hold the engine entirely still. The pump must continue on its own.
        Thread.sleep(forTimeInterval: 1)
        let held = pump.statistics
        #expect(held.sent >= 30)
        #expect(held.repeated == held.sent - 1)
        input.refTime = clock.now
        engine.publish(input)
        engine.start(rate: 40)
        // No new host publications for five seconds. Keep the engine alive throughout.
        withExtendedLifetime(engine) { Thread.sleep(forTimeInterval: 5) }
        let stats = pump.statistics
        let capture = receiver.capture.withLock { $0 }
        let times = capture.times
        let gaps = zip(times, times.dropFirst()).map { ($1 - $0) * 1000 }.sorted()
        let first = try #require(times.first)
        let last = try #require(times.last)
        let peak = try #require(gaps.last)
        let hz = Double(gaps.count) / (last - first)
        let changes = Set(capture.levels.dropFirst(held.sent)).count
        print(String(format: "LOAD hold=%d sent=%d repeated=%d rate=%.2fHz p95gap=%.3fms maxgap=%.3fms dimmerValues=%d",
                     held.sent, stats.sent, stats.repeated, hz, gaps[(gaps.count - 1) * 95 / 100], peak, changes))
        #expect(changes > 1)
        #expect(stats.failed == 0)
        #expect(hz >= 38)
        #expect(peak < 100)
    }
}

private let soakSeconds = Int(ProcessInfo.processInfo.environment["FOTON_SOAK_SECONDS"] ?? "") ?? 0

@Suite(.enabled(if: soakSeconds >= 30))
struct OutputSoakTests {
    // Only the pump queue touches these counters. Never retain individual packets or timestamps.
    final class Receiver: FrameOutput, @unchecked Sendable {
        let clock = ShowClock()
        var lastError: String?
        var attempts = 0
        var previous = 0.0
        let maxGap = OSAllocatedUnfairLock(initialState: 0.0)

        func send(frames: [Int: [UInt8]], settings: OutputSettings) -> DMXOutput.Result {
            guard !frames.isEmpty else { return .idle }
            let now = clock.now
            if attempts > 0 { maxGap.withLock { $0 = max($0, now - previous) } }
            previous = now
            attempts += 1
            guard frames.count == 32, frames.allSatisfy({
                DMXPacket.artDmx(universe: $0.key - 1, sequence: 1, data: $0.value).count == 530
            }) else { return .failed }
            let phase = attempts % 400
            lastError = (200..<205).contains(phase) ? "Simulación" : nil
            if lastError != nil { return .failed }
            return phase == 300 ? .dropped : .sent
        }
    }

    private func residentMB() throws -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        try #require(status == KERN_SUCCESS)
        return Double(info.resident_size) / 1048576
    }

    @Test func sustainedOutput() throws {
        let receiver = Receiver()
        let pump = OutputPump(output: receiver)
        let recoveries = OSAllocatedUnfairLock(initialState: 0)
        pump.onError = { if $0 == nil { recoveries.withLock { $0 += 1 } } }
        let clock = ShowClock()
        let engine = LightEngine(pump: pump, clock: clock)
        var input = OutputLoadTests().rig(1000)
        engine.publish(input)
        engine.step()
        engine.start(rate: 40)
        pump.start(rate: 40)
        let start = clock.now
        var nextSample = 5.0, baseline = 0.0, peak = 0.0
        while clock.now - start < Double(soakSeconds) {
            let elapsed = clock.now - start
            if elapsed >= nextSample {
                let rss = try residentMB()
                if baseline == 0 { baseline = rss }
                peak = max(peak, rss)
                nextSample += 5
            }
            // Simulate a five-second UI stall every thirty seconds.
            if elapsed.truncatingRemainder(dividingBy: 30) < 25 {
                input.refTime = clock.now
                input.seconds = elapsed
                input.beats = elapsed * 2
                engine.publish(input)
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        let stats = pump.statistics
        let hz = Double(stats.sent + stats.failed + stats.dropped) / (clock.now - start)
        let gap = receiver.maxGap.withLock { $0 * 1000 }
        let recovered = recoveries.withLock { $0 }
        let end = try residentMB()
        print(String(format: "SOAK seconds=%d attempts=%.2fHz maxGap=%.2fms sent=%d repeated=%d failed=%d dropped=%d recovered=%d RSS MiB start=%.1f peak=%.1f end=%.1f",
                     soakSeconds, hz, gap, stats.sent, stats.repeated, stats.failed, stats.dropped, recovered, baseline, max(peak, end), end))
        #expect(hz >= 38)
        #expect(gap < 100)
        #expect(stats.dropped > 0)
        #expect(recovered > 0)
        #expect((0...5).contains(stats.failed - recovered * 5))
        #expect(end - baseline < 64)
    }
}
