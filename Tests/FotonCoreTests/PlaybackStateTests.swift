import Foundation
import Testing
@testable import FotonCore

@Suite struct PlaybackStateTests {
    private func sample() -> Show {
        var show = Show()
        let phaser = Phaser(name: "Pulse", fixtureIDs: [], attribute: .dimmer, running: false)
        show.phasers = [phaser]
        show.markers.append(Marker(name: "Second", hue: 0.5, spatial: SpatialSnapshot(center: .zero)))
        let cue = Cue(name: "Move", fade: 4, markers: [
            Marker.mainID: SpatialSnapshot(center: Vec3(8, 0, 0), radius: 6),
            show.markers[1].id: SpatialSnapshot(center: Vec3(0, 0, 10))
        ], phasers: [phaser.id])
        show.cueLists = [CueList(name: "Main", cues: [cue])]
        show.bpm = 120
        return show
    }

    @Test func saveDuringFadeKeepsProgrammedValues() throws {
        let source = sample()
        let runner = ShowRunner(show: source)
        runner.go(list: nil)
        runner.followTempo(150)
        let frame = runner.tick(time: 2)
        #expect(frame.markers[0].spatial.center.x == 4)
        #expect(frame.phasers[0].running)
        #expect(frame.beatsRate == 2.5)
        #expect(!runner.hasChanges)
        let saved = try ShowFile.decode(ShowFile.encode(runner.document))
        #expect(saved.markers == source.markers)
        #expect(saved.phasers == source.phasers)
        #expect(saved.bpm == 120)
        #expect(saved.cueLists[0].cues[0].markers == source.cueLists[0].cues[0].markers)
        runner.load(saved)
        #expect(runner.bpm == 120)
        #expect(runner.tick(time: 5).markers == source.markers)
        #expect(!runner.show.phasers[0].running)
    }

    @Test func editWhilePlayingPersistsOnlyTheFieldsEdited() {
        let source = sample()
        let runner = ShowRunner(show: source)
        runner.go(list: nil)
        runner.followTempo(150)
        runner.tick(time: 2)
        runner.edit {
            $0.phasers[0].name = "Renamed"
            $0.markers[0].name = "Singer"
            $0.markers.reverse()
        }
        #expect(runner.hasChanges)
        #expect(runner.document.phasers[0].name == "Renamed")
        #expect(!runner.document.phasers[0].running)
        #expect(runner.show.phasers[0].running)
        #expect(runner.document.markers[1].name == "Singer")
        #expect(runner.document.markers[1].spatial == source.markers[0].spatial)
        #expect(runner.tick(time: 4).markers[1].spatial.center.x == 8)
        #expect(runner.document.bpm == 120)
        runner.setBPM(150)
        runner.followTempo(140)
        #expect(runner.bpm == 140)
        #expect(runner.document.bpm == 150)
    }

    @Test func dragTakesOverOneMarkerWithoutSavingItsInterpolatedRadius() {
        let runner = ShowRunner(show: sample())
        runner.go(list: nil)
        runner.tick(time: 2)
        let point = Vec3(-1, 0, 3)
        runner.edit { $0.markers[0].spatial.center = point }
        let frame = runner.tick(time: 4)
        #expect(frame.markers[0].spatial.center == point)
        #expect(frame.markers[1].spatial.center.z == 10)
        #expect(runner.document.markers[0].spatial.center == point)
        #expect(runner.document.markers[0].spatial.radius == 2)
        #expect(runner.document.markers[1].spatial.center == .zero)
    }

    @Test func undoRenamePreservesTheCurrentFadeAndPhaser() {
        let original = sample()
        var document = original
        var engine = PlaybackEngine()
        engine.perform(.go, list: original.cueLists[0], show: document, output: [], time: 0)
        engine.advanceMarkers(time: 1)
        var edited = engine.liveShow(document)
        edited.markers[0].name = "New name"
        edited.phasers[0].name = "New effect"
        engine.commit(edited, to: &document)
        engine.advanceMarkers(time: 2)
        engine.restore(from: document, to: original)
        engine.advanceMarkers(time: 4)
        let live = engine.liveShow(original)
        #expect(live.markers[0].name == original.markers[0].name)
        #expect(live.markers[0].spatial.center.x == 8)
        #expect(live.phasers[0].name == original.phasers[0].name)
        #expect(live.phasers[0].running)
    }

    @Test func offDoesNotOverwriteAnInitiallyRunningPhaser() {
        var show = sample()
        show.phasers[0].running = true
        let runner = ShowRunner(show: show)
        runner.go(list: nil)
        runner.off(list: nil)
        #expect(!runner.show.phasers[0].running)
        #expect(runner.document.phasers[0].running)
    }
}

@Suite struct ShowHistoryTests {
    @Test func programmerUndoDoesNotDirtyTheDocument() {
        var history = ShowHistory()
        let show = Show(), programmer = Programmer()
        history.record(show: show, programmer: programmer, affectsShow: false, time: 0)
        #expect(history.canUndo)
        _ = history.undo(show: show, programmer: programmer)
        #expect(!history.hasUnsavedChanges)
        _ = history.redo(show: show, programmer: programmer)
        #expect(!history.hasUnsavedChanges)
    }

    @Test func saveSplitsDragAndBranchingDoesNotReuseSavedRevision() {
        var history = ShowHistory()
        var show = Show()
        let programmer = Programmer()
        history.record(show: show, programmer: programmer, affectsShow: true, time: 0)
        show.bpm = 125
        history.markSaved()
        history.record(show: show, programmer: programmer, affectsShow: true, time: 0.1)
        show.bpm = 126
        history.record(show: show, programmer: programmer, affectsShow: true, time: 0.2)
        show.bpm = 127
        let saved = history.undo(show: show, programmer: programmer)
        #expect(saved?.show.bpm == 125)
        #expect(!history.hasUnsavedChanges)
        _ = history.undo(show: show, programmer: programmer)
        #expect(history.hasUnsavedChanges)
        history.record(show: show, programmer: programmer, affectsShow: true, time: 1)
        #expect(!history.canRedo)
        #expect(history.hasUnsavedChanges)
    }

    @Test func recoveredShowRemainsDirtyUntilSaved() {
        var history = ShowHistory(recovering: true)
        #expect(history.hasUnsavedChanges)
        history.markSaved()
        #expect(!history.hasUnsavedChanges)
    }
}
