import Foundation
import Testing
@testable import FotonCore

@Suite struct ConsoleCommandTests {
    @Test func allSurfacesProduceTheSameExecutorOutput() throws {
        let show = SampleShow.make()
        let id = show.cueLists[0].id
        let local = ShowRunner(show: show)
        local.execute(.go, on: id)
        var pad = GamepadMapper()
        let event = pad.button(.a, pressed: true, status: local.status(showName: "Test"))
        guard case .action(let gamepad) = event.first else {
            Issue.record("Expected a GO command")
            return
        }
        let note = try #require(MIDIEvent(status: 0x90, data1: 36, data2: 100))
        let midi = try #require(MIDIMap.standard.action(for: note))
        let osc = try #require(OSC.action(for: OSCMessage("/foton/exec/1/go")))
        let ipad = try #require(OSC.action(for: ConsoleCommand.go(list: 1).oscMessage))
        let expected = [0.0, 0.5, 1.0].map { local.renderNow(time: $0) }
        for command in [gamepad, midi, osc, ipad] {
            let runner = ShowRunner(show: show)
            runner.perform(command)
            #expect(runner.cueIndex(of: id) == 0)
            let actual = [0.0, 0.5, 1.0].map { runner.renderNow(time: $0) }
            #expect(actual == expected)
        }
    }

    @Test func invalidExecutorNeverFallsBackToSelection() {
        let runner = ShowRunner(show: SampleShow.make())
        let id = runner.show.cueLists[0].id
        runner.perform(.go(list: nil))
        for n in [0, -1, Int.min, Int.max, 3] {
            runner.perform(.go(list: n))
            #expect(runner.cueIndex(of: id) == 0)
            runner.perform(.off(list: n))
            #expect(runner.cueIndex(of: id) == 0)
            runner.perform(.group(n))
            runner.perform(.preset(feature: n, number: n))
        }
        runner.perform(.go(list: nil))
        runner.perform(.back(list: 99))
        #expect(runner.cueIndex(of: id) == 1)
        runner.perform(.back(list: nil))
        #expect(runner.cueIndex(of: id) == 0)
        #expect(OSC.action(for: OSCMessage("/foton/goto", [.int(1), .string("unknown")])) == nil)
    }

    @Test func idAndNumberResolveAfterReordering() {
        let runner = ShowRunner(show: SampleShow.make())
        let first = runner.show.cueLists[0].id
        runner.edit { $0.cueLists.reverse() }
        runner.execute(.level(0.3), on: first)
        runner.perform(.level(list: 1, 0.8))
        #expect(runner.level(of: first) == 0.3)
        #expect(runner.level(of: runner.show.cueLists[0].id) == 0.8)
        runner.execute(.flash(true), on: first)
        runner.perform(.flash(list: 2, false))
        #expect(runner.flashing.isEmpty)
        #expect(runner.cueIndex(of: first) == nil)
    }

    @Test func mastersAndEffectsUseOneSetOfRules() {
        let runner = ShowRunner(show: SampleShow.make())
        runner.perform(.master(-1))
        runner.perform(.master(.nan))
        runner.perform(.speed(4))
        runner.perform(.speed(.infinity))
        #expect(runner.grandMaster == 0)
        #expect(runner.speedMaster == 2)
        runner.perform(.group(1))
        runner.perform(.chase(.eighth))
        #expect(runner.liveFX.chaseFixtures == runner.show.groups[0].fixtureIDs)
        runner.liveFX.strobeDuty = 0.35
        runner.perform(.blinder(nil))
        #expect(runner.liveFX.blinder)
        runner.perform(.fxOff)
        #expect(!runner.liveFX.isActive)
        #expect(runner.liveFX.strobeDuty == 0.35)
    }

    @Test func positionAndRawParametersUseTheSelectedFixtures() throws {
        let show = SampleShow.make()
        let runner = ShowRunner(show: show)
        let spot = try #require(show.fixtures.first { $0.profile.isMovingHead })
        runner.select([spot.id])
        var visible = spot
        visible.state.tilt = 24
        runner.mixed = [visible]
        // The output carries a tilt phaser's offset; freezing tilt must ignore it.
        var modulated = visible
        modulated.state.tilt = 24 + 15
        runner.output = [modulated]
        runner.perform(.param("pan", 0.75))
        #expect(runner.programmer[spot.id].pan == spot.profile.panRange / 4)
        #expect(runner.programmer[spot.id].tilt == 24)
        runner.perform(.param("tilt", 0.5))
        #expect(runner.programmer[spot.id].tilt == 0)
        #expect(runner.programmer[spot.id].pan == spot.profile.panRange / 4)
        let channel = try #require(spot.mode.channels.first { !$0.kind.isContinuous })
        runner.perform(.param("raw:" + channel.name, 0.5))
        #expect(runner.programmer[spot.id].raw[channel.name] == 128)
        runner.perform(.param("raw:Missing", 1))
        #expect(runner.programmer[spot.id].raw["Missing"] == nil)
        runner.setParameter(.pan, 0.25, perFixtureRange: true)
        #expect(runner.programmer[spot.id].pan == -spot.profile.panRange / 4)
    }

    @Test func nudgeStartsFromTheMixNotThePhaserOutput() throws {
        let show = SampleShow.make()
        let runner = ShowRunner(show: show)
        let spot = try #require(show.fixtures.first { $0.profile.isMovingHead })
        runner.select([spot.id])
        var mixed = spot
        mixed.state.pan = 10
        mixed.state.tilt = 20
        runner.mixed = [mixed]
        var modulated = mixed
        modulated.state.pan = 40
        modulated.state.tilt = 50
        runner.output = [modulated]
        runner.perform(.nudge(pan: 5, tilt: 0))
        #expect(runner.programmer[spot.id].pan == 15)
        #expect(runner.programmer[spot.id].tilt == 20)
    }

    @Test func designQueriesAndEditsHaveSeparateCommitBehavior() throws {
        let show = SampleShow.make()
        let query = try ConsoleCommand.Design(["op": "summary"]).apply(to: show, library: [])
        #expect(query.edited == nil)
        let result = try ConsoleCommand.Design(["op": "marker", "name": "Singer"]).apply(to: show, library: [])
        #expect(result.edited?.markers.count == show.markers.count + 1)
        #expect(!show.markers.contains { $0.name == "Singer" })
        #expect(throws: DesignOps.Failure.self) {
            try ConsoleCommand.Design(["op": "marker"]).apply(to: show, library: [])
        }
    }
}
