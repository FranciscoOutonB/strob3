import Foundation
import Testing
@testable import FotonCore

/// Each executor starts and stops only the phasers its cues run, so one executor per group can run its
/// own effects without switching off the others'.
@Suite struct ExecutorPhaserTests {
    private func show() -> (Show, Phaser, Phaser) {
        var show = SampleShow.make()
        show.phasers = []
        show.audioLinks = []
        let ids = show.fixtures.map(\.id)
        let a = Phaser(name: "A", fixtureIDs: Array(ids.prefix(2)), attribute: .dimmer, running: false)
        let b = Phaser(name: "B", fixtureIDs: Array(ids.suffix(2)), attribute: .dimmer, running: false)
        let free = Phaser(name: "Suelto", fixtureIDs: ids, attribute: .dimmer, running: true)
        show.phasers = [a, b, free]
        var a1 = Cue(name: "A con phaser", phasers: [a.id]); a1.number = 1
        var a2 = Cue(name: "A sin phaser", phasers: []); a2.number = 2
        var b1 = Cue(name: "B con phaser", phasers: [b.id]); b1.number = 1
        show.cueLists = [CueList(name: "A", cues: [a1, a2]), CueList(name: "B", cues: [b1])]
        return (show, a, b)
    }

    @Test func goOnOneExecutorLeavesTheOthersPhasers() {
        let (s, a, b) = show()
        let r = ShowRunner(show: s)
        let running = { Set(r.show.phasers.filter(\.running).map(\.name)) }
        r.go(list: s.cueLists[0].id)
        r.go(list: s.cueLists[1].id)
        #expect(running() == ["A", "B", "Suelto"])
        r.go(list: s.cueLists[0].id) // A's cue 2 stops A only
        #expect(running() == ["B", "Suelto"])
        r.go(list: s.cueLists[0].id) // wraps to cue 1
        r.off(list: s.cueLists[1].id) // B off stops B only
        #expect(running() == ["A", "Suelto"])
        #expect(s.cueLists[0].ownedPhasers == [a.id] && s.cueLists[1].ownedPhasers == [b.id])
    }

    @Test func executorsCanBeReordered() {
        var (s, _, _) = show()
        s.cueLists.append(CueList(name: "C"))
        let c = s.cueLists[2].id
        let moved = s.moveCueList(c, to: 0)
        #expect(moved && s.cueLists.map(\.name) == ["C", "A", "B"])
        let toEnd = s.moveCueList(c, to: 99) // clamped to the end
        #expect(toEnd && s.cueLists.map(\.name) == ["A", "B", "C"])
        let same = s.moveCueList(c, to: 2) // already there
        let unknown = s.moveCueList(UUID(), to: 0)
        #expect(!same && !unknown)
        // Survives saving.
        let saved = try? ShowFile.decode(ShowFile.encode(s))
        #expect(saved?.cueLists.map(\.name) == ["A", "B", "C"])
    }
}
