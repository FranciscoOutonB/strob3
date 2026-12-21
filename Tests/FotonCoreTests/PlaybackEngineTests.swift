import Foundation
import Testing
@testable import FotonCore
@testable import FotonOutput

@Suite struct PlaybackIntegrationTests {
    @Test func renderAdvancesMarkerWithoutAnotherHostTick() {
        var show = Show()
        var spot = Fixture(name: "Spot", profile: BuiltInLibrary.movingSpot, position: Vec3(0, 5, 0))
        spot.follow = .marker(Marker.mainID)
        show.fixtures = [spot]
        let cue = Cue(name: "Move", fade: 4, markers: [Marker.mainID: SpatialSnapshot(center: Vec3(5, 0, 0))])
        show.cueLists = [CueList(name: "Main", cues: [cue])]
        let runner = ShowRunner(show: show)
        runner.go(list: nil)
        let input = runner.tick(time: 0)
        func render(_ time: Double) -> [Int: [UInt8]] {
            LightEngine.compute(input, time: time, seconds: time, beats: 2 * time, previous: [:]).frames
        }
        #expect(render(0) != render(2))
        #expect(render(2) != render(4))
        #expect(render(2) == runner.renderNow(time: 2))
        #expect(render(4) == runner.renderNow(time: 4))
        #expect(runner.engineInput(time: 4, audio: nil).markerFade == nil)
    }

    @Test func swapPreservesRunningExecutorsAndResetsOnLoad() {
        var show = Show()
        let list = CueList(name: "Solo", cues: [Cue(name: "First")])
        show.cueLists = [list]
        let runner = ShowRunner(show: show)
        runner.setSwap(list.id, true)
        #expect(runner.cueIndex(of: list.id) == 0)
        runner.setSwap(list.id, false)
        #expect(runner.cueIndex(of: list.id) == nil)
        runner.go(list: list.id)
        runner.setSwap(list.id, true)
        runner.setSwap(list.id, false)
        #expect(runner.cueIndex(of: list.id) == 0)
        runner.setSwap(list.id, true)
        runner.load(show)
        #expect(runner.flashing.isEmpty)
        #expect(runner.swapping == nil)
        #expect(runner.cueIndex(of: list.id) == nil)
    }

    @Test func resumeUsesTheSamePhaseAsTheEngine() {
        let runner = ShowRunner()
        runner.tick(time: 10)
        #expect(runner.tick(time: 11).seconds == 1)
        #expect(runner.tick(time: 16).seconds == 3)
        #expect(ShowClock.elapsed(from: 2, to: 1) == 0)
    }

    @Test func pumpRepeatsWithoutAnotherRender() async throws {
        struct Sink: FrameOutput {
            var lastError: String? { nil }
            func send(frames: [Int: [UInt8]], settings: OutputSettings) -> DMXOutput.Result {
                frames[1] == [42] ? .sent : .failed
            }
        }
        let pump = OutputPump(output: Sink())
        pump.publish([1: [42]], settings: OutputSettings())
        pump.start(rate: 40)
        let deadline = ContinuousClock.now + .seconds(2)
        while pump.framesSent < 4 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let stats = pump.statistics
        #expect(stats.sent >= 4)
        #expect(stats.repeated == stats.sent - 1)
        #expect(stats.failed == 0)
    }

    @Test func outputCountsOnlyCompletedWrites() {
        var stats = OutputStatistics()
        let output = DMXOutput()
        var settings = OutputSettings()
        let frames = [1: [UInt8](repeating: 0, count: 512)]
        stats.record(output.send(frames: frames, settings: settings), generation: 1)
        settings.enabled = true
        stats.record(output.send(frames: [:], settings: settings), generation: 1)
        #expect(stats == OutputStatistics())
        settings.host = "invalid"
        stats.record(output.send(frames: frames, settings: settings), generation: 1)
        stats.record(.dropped, generation: 1)
        #expect(stats.dropped == 1)
        #expect(stats.failed == 1)
        #expect(stats.sent == 0)
        stats.record(.sent, generation: 1)
        stats.record(.sent, generation: 1)
        stats.record(.sent, generation: 2)
        #expect(stats.sent == 3)
        #expect(stats.repeated == 1)
    }

    @Test func discardInvalidatesQueuedRecovery() throws {
        let key = UUID().uuidString
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        let recovery = ShowAutosave(url: url, sourceKey: key)
        defer { recovery.remove() }
        var show = Show()
        recovery.schedule(show, source: nil)
        show.bpm = 135
        recovery.schedule(show, source: url)
        recovery.waitForPendingWrites()
        let saved = try ShowFile.decode(Data(contentsOf: url))
        #expect(saved.bpm == 135)
        #expect(UserDefaults.standard.string(forKey: key) == url.path)
        recovery.schedule(show, source: nil)
        recovery.remove()
        recovery.waitForPendingWrites()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(UserDefaults.standard.string(forKey: key) == nil)
    }
}
