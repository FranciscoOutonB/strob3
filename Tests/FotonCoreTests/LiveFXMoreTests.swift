import Foundation
import Testing
@testable import FotonCore

/// Pulse, sparkle, color flash, kill, chase patterns and the FX scope.
@Suite struct LiveFXMoreTests {
    private func dimmers(_ n: Int) -> [Fixture] {
        (0..<n).map { i in
            var f = Fixture(name: "D\(i)", profile: BuiltInLibrary.dimmer)
            f.state[.intensity] = 1
            return f
        }
    }

    @Test func pulseHitsAndDecays() {
        #expect(LiveFX.pulseLevel(beats: 0, division: .quarter) == 1)
        #expect(LiveFX.pulseLevel(beats: 0.5, division: .quarter) == 0.25)
        #expect(LiveFX.pulseLevel(beats: 1, division: .quarter) == 1) // next beat
        var fixtures = dimmers(1)
        var fx = LiveFX()
        fx.pulse = .quarter
        fx.apply(to: &fixtures, beats: 0.5) { $0.state }
        #expect(fixtures[0].state[.intensity] == 0.25)
    }

    @Test func chasePatterns() {
        func lit(_ p: ChasePattern, _ beats: Double, count: Int = 4) -> [Int] {
            (0..<count).filter { LiveFX.chaseLevel(p, beats: beats, division: .quarter, index: $0, count: count) == 1 }
        }
        #expect(lit(.forward, 1) == [1])
        #expect(lit(.backward, 0) == [3] && lit(.backward, 1) == [2])
        // Bounce over 4: 0 1 2 3 2 1 0 …
        #expect((0..<7).map { lit(.bounce, Double($0)) } == [[0], [1], [2], [3], [2], [1], [0]])
        #expect(lit(.oddEven, 0) == [0, 2])
        #expect(lit(.oddEven, 1) == [1, 3])
        #expect(LiveFX.chaseLevel(.wave, beats: 2, division: .quarter, index: 2, count: 4) == 1)
        #expect(LiveFX.chaseLevel(.wave, beats: 2, division: .quarter, index: 0, count: 4) == 0)
    }

    @Test func sparkleIsStableWithinAStepAndFollowsDensity() {
        let a = (0..<200).map { LiveFX.sparkleLit(beats: 1.0, division: .eighth, index: $0, density: 0.3) }
        let b = (0..<200).map { LiveFX.sparkleLit(beats: 1.2, division: .eighth, index: $0, density: 0.3) } // same step
        let c = (0..<200).map { LiveFX.sparkleLit(beats: 1.6, division: .eighth, index: $0, density: 0.3) } // later step
        #expect(a == b)
        #expect(a != c)
        let share = Double(a.filter { $0 }.count) / 200
        #expect(share > 0.15 && share < 0.45)
    }

    @Test func colorFlashPaintsAndOpens() {
        var f = Fixture(name: "PAR", profile: BuiltInLibrary.rgbwPar)
        f.state[.intensity] = 0
        var fixtures = [f]
        var fx = LiveFX()
        fx.colorFlash = .red
        fx.apply(to: &fixtures, beats: 0) { LiveLook.openWhite($0, from: $0.state) }
        let s = fixtures[0].state
        #expect(s[.red] == 1 && s[.green] == 0 && s[.blue] == 0)
        if fixtures[0].mode.has(.white) { #expect(s[.white] == 0) }
        #expect(s[.intensity] == 1)
        #expect(FlashColor(name: "Ámbar") == .amber && FlashColor(name: "uv") == .uv && FlashColor(name: "x") == nil)
    }

    @Test func killAndScope() {
        var fixtures = dimmers(3)
        var fx = LiveFX()
        fx.kill = true
        fx.targets = [fixtures[0].id, fixtures[2].id]
        fx.apply(to: &fixtures, beats: 0) { $0.state }
        #expect(fixtures.map { $0.state[.intensity] } == [0, 1, 0])
    }

    @Test func scopedChaseOnlyTouchesItsFixtures() {
        var fixtures = dimmers(4)
        var fx = LiveFX()
        fx.chase = .quarter
        fx.targets = [fixtures[2].id, fixtures[3].id]
        fx.apply(to: &fixtures, beats: 1) { $0.state } // step 1 of 2 → second target
        #expect(fixtures.map { $0.state[.intensity] } == [1, 1, 0, 1])
    }

    @Test func newFXCommandsAndRemote() throws {
        #expect(try CommandParser.parse("pulso") == [.pulse(.quarter)])
        #expect(try CommandParser.parse("pulse 8") == [.pulse(.eighth)])
        #expect(try CommandParser.parse("sparkle off") == [.sparkle(nil)])
        #expect(try CommandParser.parse("corte") == [.kill(nil)])
        #expect(try CommandParser.parse("kill off") == [.kill(false)])
        #expect(try CommandParser.parse("fxcolor azul") == [.colorFlash(.blue)])
        #expect(try CommandParser.parse("fxcolor off") == [.colorFlash(nil)])
        #expect(throws: CommandError.self) { try CommandParser.parse("fxcolor morado") }
        #expect(OSC.action(for: OSCMessage("/foton/pulse", [.int(4)])) == .pulse(.quarter))
        #expect(OSC.action(for: OSCMessage("/foton/fxcolor", [.string("rojo")])) == .colorFlash(.red))
        #expect(OSC.action(for: OSCMessage("/foton/kill", [.int(1)])) == .kill(true))
        for action in [RemoteAction.pulse(.eighth), .sparkle(nil), .kill(false), .colorFlash(.uv)] {
            #expect(OSC.action(for: action.oscMessage) == action)
        }
    }
}
