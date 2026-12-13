import Foundation
import Testing
@testable import FotonCore

@Suite struct GamepadMapperTests {
    private func status(executors: Int = 3, level: Double = 0.5, groups: Int = 4) -> RemoteStatus {
        var s = RemoteStatus()
        s.executors = (1...max(executors, 1)).prefix(executors).map {
            .init(name: "E\($0)", cueNumber: "", cueName: "", level: level, active: false)
        }
        s.groups = (0..<groups).map { .init(name: "G\($0 + 1)") }
        s.master = 0.47
        s.speed = 1
        return s
    }

    private func actions(_ events: [GamepadEvent]) -> [RemoteAction] {
        events.compactMap { if case .action(let a) = $0 { a } else { nil } }
    }

    @Test func faceButtonsDriveTheChosenExecutor() {
        var m = GamepadMapper()
        let s = status()
        #expect(actions(m.button(.a, pressed: true, status: s)) == [.go(list: 1)])
        _ = m.button(.dpadRight, pressed: true, status: s)
        _ = m.button(.dpadRight, pressed: true, status: s)
        _ = m.button(.dpadRight, pressed: true, status: s) // clamps at the last executor
        #expect(m.executor == 3)
        #expect(actions(m.button(.b, pressed: true, status: s)) == [.back(list: 3)])
        #expect(actions(m.button(.y, pressed: true, status: s)) == [.off(list: 3)])
        #expect(actions(m.button(.dpadUp, pressed: true, status: s)) == [.level(list: 3, 0.6)])
        #expect(actions(m.button(.dpadDown, pressed: true, status: s)) == [.level(list: 3, 0.4)])
    }

    @Test func flashReleasesTheExecutorItPressed() {
        var m = GamepadMapper()
        let s = status()
        #expect(actions(m.button(.x, pressed: true, status: s)) == [.flash(list: 1, true)])
        _ = m.button(.dpadRight, pressed: true, status: s)
        #expect(actions(m.button(.x, pressed: false, status: s)) == [.flash(list: 1, false)])
        #expect(actions(m.button(.x, pressed: false, status: s)).isEmpty)
    }

    @Test func shiftLayerRunsMastersAndFX() {
        var m = GamepadMapper()
        var s = status()
        _ = m.button(.view, pressed: true, status: s)
        #expect(actions(m.button(.a, pressed: true, status: s)) == [.tap])
        #expect(actions(m.button(.b, pressed: true, status: s)) == [.fxOff])
        #expect(actions(m.button(.dpadUp, pressed: true, status: s)) == [.master(0.5)])
        #expect(actions(m.button(.dpadDown, pressed: true, status: s)) == [.master(0.4)])
        #expect(actions(m.button(.dpadRight, pressed: true, status: s)) == [.speed(1.1)])
        #expect(actions(m.button(.x, pressed: true, status: s)) == [.strobe(.sixteenth)])
        s.strobe = 16
        #expect(actions(m.button(.x, pressed: true, status: s)) == [.strobe(nil)])
        // Blinder is momentary, and lets go even if shift is released first.
        #expect(actions(m.button(.y, pressed: true, status: s)) == [.blinder(true)])
        _ = m.button(.view, pressed: false, status: s)
        #expect(actions(m.button(.y, pressed: false, status: s)) == [.blinder(false)])
        // Without shift A is GO again.
        #expect(actions(m.button(.a, pressed: true, status: s)) == [.go(list: 1)])
    }

    @Test func shouldersWalkGroupsOrCalibration() {
        var m = GamepadMapper()
        let s = status(groups: 3)
        #expect(actions(m.button(.rightShoulder, pressed: true, status: s)) == [.group(1)])
        #expect(actions(m.button(.leftShoulder, pressed: true, status: s)) == [.group(3)])
        #expect(actions(m.button(.rightShoulder, pressed: true, status: s)) == [.group(1)])
        m.calibrating = true
        #expect(m.button(.rightShoulder, pressed: true, status: s) == [.calibrationStep(1)])
        #expect(m.button(.rightStick, pressed: true, status: s).isEmpty)
        m.calibrating = false
        #expect(m.button(.rightStick, pressed: true, status: s) == [.aimAtMarker])
        #expect(actions(m.button(.leftStick, pressed: true, status: s)) == [.position(pan: 0, tilt: 0)])
        #expect(actions(m.button(.menu, pressed: true, status: s)) == [.blackout(nil)])
    }

    @Test func emptyShowDoesNothingAndDisconnectReleases() {
        var m = GamepadMapper()
        #expect(m.button(.a, pressed: true, status: status(executors: 0, groups: 0)).isEmpty)
        #expect(m.button(.rightShoulder, pressed: true, status: status(executors: 0, groups: 0)).isEmpty)
        let s = status()
        _ = m.button(.x, pressed: true, status: s)
        _ = m.button(.view, pressed: true, status: s)
        _ = m.button(.y, pressed: true, status: s)
        let released = Set(actions(m.releaseAll()).map { "\($0)" })
        #expect(released == ["\(RemoteAction.flash(list: 1, false))", "\(RemoteAction.blinder(false))"])
        #expect(!m.shift)
    }

    @Test func sticksAreCoarseAndFine() {
        let still = GamepadMapper.sticks(left: (0.1, -0.1), right: (0, 0), trigger: 0, dt: 0.1)
        #expect(still.pan == 0 && still.tilt == 0) // dead zone
        let coarse = GamepadMapper.sticks(left: (1, 0), right: (0, 0), trigger: 0, dt: 0.1)
        let fine = GamepadMapper.sticks(left: (0, 0), right: (1, 0), trigger: 0, dt: 0.1)
        let slow = GamepadMapper.sticks(left: (1, 0), right: (0, 0), trigger: 1, dt: 0.1)
        #expect(abs(coarse.pan - 12) < 1e-9)
        #expect(abs(fine.pan - 1.2) < 1e-9)
        #expect(abs(slow.pan - 1.2) < 1e-9)
    }

    @Test func showRunnerMovesHeadsWithTheSticks() throws {
        let runner = ShowRunner()
        runner.load(SampleShow.make())
        let spot = try #require(runner.show.fixtures.first { $0.profile.isMovingHead })
        runner.select([spot.id], add: false)
        runner.perform(.position(pan: 10, tilt: -5))
        runner.perform(.nudge(pan: 2, tilt: 1))
        #expect(runner.programmer[spot.id].pan == 12)
        #expect(runner.programmer[spot.id].tilt == -4)
        runner.perform(.nudge(pan: 10_000, tilt: 0))
        #expect(runner.programmer[spot.id].pan == spot.profile.panRange / 2)
    }
}
