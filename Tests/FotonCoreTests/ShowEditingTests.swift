import Foundation
import Testing
@testable import FotonCore

/// Editing on the iPad (ShowRunner): phasers, pixel patterns, patch, and the MIDI map shared with the Mac.
@Suite struct ShowEditingTests {
    private func runner() -> ShowRunner {
        var show = SampleShow.make()
        show.phasers = [] // start clean: the sample's phaser would move the levels
        show.audioLinks = []
        return ShowRunner(show: show)
    }

    @Test func newPhaserRunsOnTheSelectionAndSaves() throws {
        let r = runner()
        let pars = r.show.groups[0].fixtureIDs
        #expect(r.addPhaser(.dimmer) == nil) // nothing selected
        r.select(pars)
        let id = try #require(r.addPhaser(.dimmer))
        #expect(r.show.phasers.first?.fixtureIDs == pars)
        #expect(r.hasChanges)
        // Pan needs moving heads: the pars don't qualify.
        #expect(r.addPhaser(.pan) == nil)

        // Running: the pars' dimmers move over time.
        r.perform(.fixtureLevel(number: 1, 1))
        let a = try #require(r.renderNow(time: 0.1)[1])
        let b = try #require(r.renderNow(time: 0.9)[1])
        #expect(Array(a[0..<12]) != Array(b[0..<12]))

        r.updatePhaser(id) { $0.speed = 1.5; $0.wings = 2 }
        let saved = try ShowFile.decode(ShowFile.encode(r.show))
        #expect(saved.phasers.first?.speed == 1.5)
        #expect(saved.phasers.first?.wings == 2)

        r.stopAllPhasers()
        #expect(r.show.phasers.allSatisfy { !$0.running })
        r.deletePhaser(id)
        #expect(r.show.phasers.isEmpty)
    }

    @Test func orderingAndPatternsKeepFixtures() throws {
        let r = runner()
        let pars = r.show.groups[0].fixtureIDs
        r.select(pars.reversed())
        let id = try #require(r.addPattern(.wave))
        #expect(r.show.patterns.first?.fixtureIDs == pars.reversed())
        let ordered = r.ordered(pars.reversed(), by: .leftToRight)
        #expect(Set(ordered) == Set(pars))
        r.updatePattern(id) { $0.level = 0.5; $0.pattern = .fire }
        let saved = try ShowFile.decode(ShowFile.encode(r.show))
        #expect(saved.patterns.first?.pattern == .fire)
        #expect(saved.patterns.first?.level == 0.5)
        r.deletePattern(id)
        #expect(r.show.patterns.isEmpty)
    }

    @Test func repatchMovesTheDMX() throws {
        let r = runner()
        let par = try #require(r.show.fixtures.first { $0.number == 1 })
        r.perform(.fixtureLevel(number: 1, 1))
        r.select([par.id])
        r.setSelectionColor(RGB(1, 0, 0), useWhite: false)
        let before = try #require(r.renderNow(time: 0.1)[1])
        #expect(before[0] > 0)
        r.repatch([par.id: (universe: 1, address: 101)])
        let after = try #require(r.renderNow(time: 0.2)[1])
        #expect(after[0] == 0)
        #expect(after[100] > 0)
        // Clamped so the footprint fits.
        r.repatch([par.id: (universe: 3, address: 600)])
        let moved = try #require(r.show.fixtures.first { $0.id == par.id })
        #expect(moved.universe == 3 && moved.lastAddress == 512)
    }

    @Test func autoPatchAndUnpatch() throws {
        let r = runner()
        let pars = r.show.groups[0].fixtureIDs
        // Pile them on one address, then auto-patch them apart.
        r.repatch(Dictionary(uniqueKeysWithValues: pars.map { ($0, (universe: 1, address: 1)) }))
        #expect(!r.show.addressConflicts().isEmpty)
        r.autoPatch(pars, universe: 1)
        #expect(r.show.addressConflicts().isEmpty)
        #expect(pars.allSatisfy { id in r.show.fixtures.first { $0.id == id }!.isPatched })
        r.unpatch([pars[0]])
        #expect(r.show.fixtures.first { $0.id == pars[0] }?.isPatched == false)
    }

    @Test func midiLearnAndFeedback() {
        var map = MIDIMap.standard
        let fader = MIDITrigger(MIDIEvent(kind: .controlChange, channel: 2, number: 20, value: 64))
        map.assign(.speed, to: fader)
        #expect(map.trigger(for: .speed) == fader)
        #expect(map.action(for: MIDIEvent(kind: .controlChange, channel: 2, number: 20, value: 127)) == .speed(2))
        // A control drives one target: reassigning it moves it.
        map.assign(.master, to: fader)
        #expect(map.trigger(for: .speed) == nil)
        map.clear(.master)
        #expect(map.trigger(for: .master) == nil)

        let r = runner()
        r.perform(.go(list: 1))
        r.blackout = true
        let s = r.status(showName: "x")
        #expect(s.isLit(.execGo(1)))
        #expect(!s.isLit(.execGo(2)))
        #expect(s.isLit(.blackout))
        #expect(s.midiTargets.contains(.execLevel(2)))
        #expect(s.midiTargets.contains(.group(1)))
    }

    @Test func macTellsTheIPadWhereToDownloadTheShow() {
        var mac = RemoteStatus()
        mac.show = "victor Chicho"
        mac.webPort = 8080
        var ipad = RemoteStatus()
        for m in mac.messages() { ipad.apply(m) }
        #expect(ipad.webPort == 8080)
        mac.webPort = 0
        for m in mac.changes(since: ipad) { ipad.apply(m) }
        #expect(ipad.webPort == 0)
    }
}
