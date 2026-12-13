import AVFoundation
import Foundation
import Testing
@testable import FotonCore

/// A real show from Foton, for the iPad runner tests (not in the repo: 50 MB). FOTON_TEST_SHOW points elsewhere.
private let realShowURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["FOTON_TEST_SHOW"]
    ?? "/Users/fran/Downloads/victor Chicho.json")
private let hasRealShow = FileManager.default.fileExists(atPath: realShowURL.path)

/// Swift writes dictionaries keyed by UUID as [key, value, key, value…] in hash order, which changes
/// between runs (on the Mac too). Read them back as dictionaries so the order doesn't count.
private func normalized(_ value: Any) -> Any {
    if let d = value as? [String: Any] { return d.mapValues(normalized) }
    guard let a = value as? [Any] else { return value }
    let pairs = a.count >= 2 && a.count % 2 == 0
        && stride(from: 0, to: a.count, by: 2).allSatisfy { (a[$0] as? String).flatMap(UUID.init(uuidString:)) != nil }
        && stride(from: 1, to: a.count, by: 2).contains { !(a[$0] is String) }
    guard pairs else { return a.map(normalized) }
    var d: [String: Any] = [:]
    for i in stride(from: 0, to: a.count, by: 2) { d[a[i] as! String] = normalized(a[i + 1]) }
    return d
}

/// Every value of `original` is in `copy`, equal (keys `copy` adds with defaults are fine).
private func contains(_ copy: Any, _ original: Any, path: String, diffs: inout [String]) {
    guard diffs.count < 20 else { return }
    switch (original, copy) {
    case let (o as [String: Any], c as [String: Any]):
        for (key, value) in o {
            guard let other = c[key] else { diffs.append("\(path).\(key) falta"); continue }
            contains(other, value, path: "\(path).\(key)", diffs: &diffs)
        }
    case let (o as [Any], c as [Any]):
        guard o.count == c.count else { diffs.append("\(path): \(o.count) → \(c.count) elementos"); return }
        for (i, (a, b)) in zip(o, c).enumerated() { contains(b, a, path: "\(path)[\(i)]", diffs: &diffs) }
    case let (o as NSObject, c as NSObject):
        if !o.isEqual(c) { diffs.append("\(path): \(o) → \(c)") }
    default:
        diffs.append("\(path): tipo distinto")
    }
}

@Suite struct ShowFileRoundTripTests {
    /// The iPad opens and saves with the same `Show` type: a show from the Mac comes back with everything in it.
    @Test(.enabled(if: hasRealShow, "falta el show real (FOTON_TEST_SHOW)"))
    func realShowRoundTripKeepsEverything() throws {
        let data = try Data(contentsOf: realShowURL)
        let show = try JSONDecoder().decode(Show.self, from: data)
        let saved = try ShowFile.encode(show)

        var diffs: [String] = []
        let original = normalized(try JSONSerialization.jsonObject(with: data))
        let copy = normalized(try JSONSerialization.jsonObject(with: saved))
        contains(copy, original, path: "show", diffs: &diffs)
        #expect(diffs.isEmpty, "\(diffs.joined(separator: "\n"))")
        // Nothing added either: the file the iPad writes is the Mac's, byte count included.
        var extra: [String] = []
        contains(original, copy, path: "show", diffs: &extra)
        #expect(extra.isEmpty, "\(extra.joined(separator: "\n"))")
        #expect(saved.count == data.count)

        // Saving again what the iPad saved changes nothing.
        let again = try ShowFile.encode(try ShowFile.decode(saved))
        var drift: [String] = []
        contains(normalized(try JSONSerialization.jsonObject(with: again)), copy, path: "show", diffs: &drift)
        #expect(drift.isEmpty)
        #expect(show.fixtures.count == 180)
        #expect(show.cueLists.count == 11)
    }

    @Test func builtShowRoundTrip() throws {
        let show = SampleShow.make()
        let data = try ShowFile.encode(show)
        let back = try ShowFile.decode(data)
        #expect(try ShowFile.encode(back).count == data.count)
        #expect(back.cueLists.map(\.cues.count) == show.cueLists.map(\.cues.count))
    }
}

/// A small show: dimmers, RGB pars and a moving spot, two cue lists, a group, a color preset and a phaser.
enum SampleShow {
    static func make() -> Show {
        var show = Show()
        var fixtures: [Fixture] = []
        for i in 0..<4 {
            var f = Fixture(name: "Par \(i + 1)", profile: BuiltInLibrary.rgbPar, address: 1 + i * 3)
            f.number = i + 1
            fixtures.append(f)
        }
        var spot = Fixture(name: "Spot", profile: BuiltInLibrary.movingSpot, address: 30)
        spot.number = 10
        fixtures.append(spot)
        var dim = Fixture(name: "Dimmer", profile: BuiltInLibrary.dimmer, universe: 2, address: 1)
        dim.number = 20
        fixtures.append(dim)
        show.fixtures = fixtures
        let pars = fixtures.prefix(4).map(\.id)

        func values(_ build: (inout FixtureValues) -> Void) -> FixtureValues {
            var v = FixtureValues()
            build(&v)
            return v
        }
        var red: [UUID: FixtureValues] = [:]
        for id in pars { red[id] = values { $0.values[.intensity] = 1; $0.values[.red] = 1; $0.values[.green] = 0; $0.values[.blue] = 0 } }
        red[spot.id] = values { $0.values[.intensity] = 0.7; $0.pan = 30; $0.tilt = -20 }
        var blue: [UUID: FixtureValues] = [:]
        for id in pars { blue[id] = values { $0.values[.blue] = 1; $0.values[.red] = 0 } }
        blue[dim.id] = values { $0.values[.intensity] = 0.5 }
        show.cueLists = [
            CueList(name: "Principal", cues: [Cue(name: "Rojo", fade: 1, values: red), Cue(name: "Azul", fade: 2, values: blue)]),
            CueList(name: "Dimmer", cues: [Cue(name: "Full", fade: 0, values: [dim.id: values { $0.values[.intensity] = 1 }])]),
        ]
        show.groups = [FixtureGroup(name: "Pars", fixtureIDs: pars)]
        var green: [UUID: FixtureValues] = [:]
        for id in pars { green[id] = values { $0.values[.red] = 0; $0.values[.green] = 1; $0.values[.blue] = 0 } }
        show.presets = [Preset(name: "Verde", feature: .color, values: green)]
        var phaser = Phaser(name: "Ola", fixtureIDs: pars, attribute: .dimmer)
        phaser.running = true
        show.phasers = [phaser]
        show.audioLinks = [AudioLink(source: .low, target: .groupDimmer(show.groups[0].id, cells: []))]
        show.bpm = 128
        return show
    }
}

@Suite struct ShowRunnerTests {
    /// Foton on the Mac, step by step as `ShowController` does it (tick → mix → engine input → `LightEngine.compute`),
    /// against the iPad runner given the same actions: every frame must be identical.
    func compareWithFoton(_ show: Show, steps: Int, actions: [Int: [RemoteAction]], grandMaster: Double = 1) -> (frames: Int, lit: Int) {
        let runner = ShowRunner(show: show)
        runner.grandMaster = grandMaster

        // Reference: the Mac's playback rules, written out.
        var macShow = show
        var playbacks: [UUID: Playback] = [:]
        var priority = 1
        var clock = EffectClock()
        var programmer = Programmer()
        var selection: [UUID] = []
        var levels: [UUID: Double] = [:]
        var previous: [UUID: FixtureState] = [:]
        var output: [Fixture] = []
        var compared = 0, lit = 0, lastTime = 0.0
        var markerFade: (from: [UUID: SpatialSnapshot], to: [UUID: SpatialSnapshot], start: Double, fade: Double, delay: Double)?
        let dt = 1 / 40.0

        func listID(_ n: Int?) -> UUID? {
            guard let n else { return macShow.cueLists.first?.id }
            return macShow.cueLists.indices.contains(n - 1) ? macShow.cueLists[n - 1].id : nil
        }
        func fire(_ id: UUID, _ index: Int, time: Double) {
            guard let list = macShow.cueLists.first(where: { $0.id == id }) else { return }
            let target = LiveMix.target(of: list, upTo: index, show: macShow)
            let visible = Dictionary(output.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
            priority += 1
            playbacks[id, default: Playback(listID: id)].go(to: index, cue: list.cues[index], target: target, visible: visible,
                                                             modes: macShow.modes, time: time, priority: priority)
            let markers = list.trackedMarkers(upTo: index)
            if !markers.isEmpty {
                let timing = list.cues[index].timing(for: .position)
                markerFade = (Dictionary(macShow.markers.map { ($0.id, $0.spatial) }, uniquingKeysWith: { a, _ in a }),
                              markers, time, timing.fade, timing.delay)
            }
            macShow.phasers = list.phaserStates(upTo: index, macShow.phasers)
        }

        for step in 0..<steps {
            let time = Double(step) * dt
            // The runner advances its clock on tick; actions land at this frame's time, like a button press.
            _ = runner.tick(time: time)
            clock.advance(by: min(max(time - lastTime, 0), 0.25), speed: 1, bpm: macShow.bpm)
            lastTime = time
            if let mf = markerFade {
                let x = mf.fade > 0 ? min(max((time - mf.start - mf.delay) / mf.fade, 0), 1) : (time - mf.start >= mf.delay ? 1 : 0)
                for (id, target) in mf.to {
                    guard let i = macShow.markers.firstIndex(where: { $0.id == id }), let from = mf.from[id] else { continue }
                    macShow.markers[i].spatial = from.interpolated(to: target, x * x * (3 - 2 * x))
                }
                if x >= 1 { markerFade = nil }
            }
            for action in actions[step] ?? [] {
                runner.perform(action)
                switch action {
                case .go(let n):
                    guard let id = listID(n), let list = macShow.cueLists.first(where: { $0.id == id }) else { break }
                    fire(id, playbacks[id]?.cueIndex.map { ($0 + 1) % list.cues.count } ?? 0, time: time)
                case .level(let n, let v): if let id = listID(n) { levels[id] = v; playbacks[id, default: Playback(listID: id)].level = v }
                case .group(let n): selection = macShow.groups[n - 1].fixtureIDs
                case .preset(_, let n):
                    let preset = macShow.presets(for: .color)[n - 1]
                    for f in macShow.fixtures where selection.contains(f.id) && preset.values[f.id] != nil {
                        programmer[f.id].remove(.color, mode: f.mode)
                        programmer[f.id].presets[.color] = preset.id
                    }
                case .off(let n):
                    if let id = listID(n), let list = macShow.cueLists.first(where: { $0.id == id }) {
                        playbacks[id]?.release()
                        macShow.phasers = list.phaserStatesAfterOff(macShow.phasers)
                    }
                default: break
                }
            }
            var input = EngineInput()
            input.refTime = time
            input.seconds = clock.seconds
            input.beats = clock.beats
            input.beatsRate = macShow.bpm / 60
            input.fixtures = macShow.fixtures
            input.playbacks = LiveMix.playbacks(Array(playbacks.values), audio: nil, flashing: [], swapping: nil)
            input.programmer = programmer
            input.presets = macShow.presetPool
            input.phasers = LiveMix.phasers(macShow.phasers, audio: nil)
            input.follows = macShow.follows
            input.patterns = macShow.patterns
            input.markers = macShow.markers
            input.grandMaster = grandMaster
            input.output = macShow.output
            let mac = LightEngine.compute(input, time: time, seconds: input.seconds, beats: input.beats, previous: previous)
            previous = Dictionary(mac.composed.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
            output = mac.composed

            let ipadInput = runner.engineInput(time: time, audio: nil)
            let ipad = LightEngine.compute(ipadInput, time: time, seconds: ipadInput.seconds, beats: ipadInput.beats,
                                           previous: runner.output.isEmpty ? [:] : Dictionary(runner.output.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a }))
            runner.output = ipad.composed
            if ipad.frames != mac.frames {
                let first = mac.frames.keys.sorted().lazy.compactMap { u -> String? in
                    let a = mac.frames[u]!, b = ipad.frames[u] ?? []
                    guard let c = a.indices.first(where: { b.indices.contains($0) ? a[$0] != b[$0] : true }) else { return nil }
                    let f = macShow.fixtures.first { $0.universe == u && c + 1 >= $0.address && c + 1 <= $0.lastAddress }
                    return "universo \(u) canal \(c + 1) (\(f?.name ?? "?")): Foton \(a[c]) iPad \(b.indices.contains(c) ? Int(b[c]) : -1)"
                }.first
                Issue.record("frame \(step) distinto: \(first ?? "universos \(mac.frames.keys.sorted()) vs \(ipad.frames.keys.sorted())")")
            }
            if ipad.frames != mac.frames { break }
            compared += 1
            lit += mac.frames.values.reduce(0) { $0 + $1.filter { $0 > 0 }.count }
        }
        _ = levels
        return (compared, lit)
    }

    @Test func sampleShowFramesMatchFoton() {
        let show = SampleShow.make()
        let result = compareWithFoton(show, steps: 200, actions: [
            0: [.go(list: 1)],
            30: [.level(list: 1, 0.6)],
            50: [.group(1), .preset(feature: 4, number: 1)],
            80: [.go(list: 1), .go(list: 2)],
            150: [.off(list: 2)],
        ], grandMaster: 0.8)
        #expect(result.frames == 200)
        #expect(result.lit > 0)
    }

    @Test(.enabled(if: hasRealShow, "falta el show real (FOTON_TEST_SHOW)"))
    func realShowFramesMatchFoton() throws {
        let show = try ShowFile.decode(try Data(contentsOf: realShowURL))
        let result = compareWithFoton(show, steps: 120, actions: [
            0: [.go(list: 2)],
            20: [.go(list: 1), .level(list: 2, 0.7)],
            60: [.go(list: 2), .go(list: 3)],
            100: [.off(list: 1)],
        ])
        #expect(result.frames == 120)
        #expect(result.lit > 0)
    }

    @Test func executorsMastersAndFX() {
        var show = SampleShow.make()
        show.phasers = [] // steady levels to check against
        let runner = ShowRunner(show: show)
        runner.perform(.go(list: 1))
        _ = runner.renderNow(time: 0)
        let full = runner.renderNow(time: 2)
        #expect(full[1]![0] > 200) // par 1 red

        runner.perform(.master(0.5))
        let half = runner.renderNow(time: 2.1)
        #expect(half[1]![0] < full[1]![0])

        runner.perform(.blackout(true))
        #expect(runner.renderNow(time: 2.2)[1]!.prefix(12).allSatisfy { $0 == 0 })
        runner.perform(.blackout(nil))
        #expect(runner.blackout == false)
        runner.perform(.master(1))

        runner.perform(.flash(list: 2, true))
        #expect(runner.renderNow(time: 2.3)[2]![0] == 255)
        runner.perform(.flash(list: 2, false))
        #expect(runner.renderNow(time: 2.4)[2]![0] == 0)

        runner.perform(.setBPM(140))
        #expect(runner.bpm == 140)
        runner.perform(.speed(3))
        #expect(runner.speedMaster == 2)
        runner.perform(.blinder(true))
        #expect(runner.renderNow(time: 2.5)[1]![0] == 255)

        let status = runner.status(showName: "Prueba")
        #expect(status.executors.count == 2)
        #expect(status.executors[0].active)
        #expect(status.blinder)
        #expect(status.groups.map(\.name) == ["Pars"])
        #expect(status.presets[3].map(\.name) == ["Verde"])
        #expect(status.fixtures.count == 6)
    }

    /// Microphone → FFT bands → the show's audio links → DMX levels.
    @Test func microphoneBandsMoveLevels() throws {
        var show = SampleShow.make()
        show.phasers = [] // only the audio link moves the pars
        let runner = ShowRunner(show: show)
        runner.perform(.go(list: 1))
        _ = runner.renderNow(time: 0)

        let analyzer = BandAnalyzer()
        analyzer.configure(sampleRate: 48_000)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        func feed(frequency: Double, amplitude: Float) throws {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
            buffer.frameLength = 1024
            let data = buffer.floatChannelData![0]
            for i in 0..<1024 { data[i] = amplitude * Float(sin(2 * .pi * frequency * Double(i) / 48_000)) }
            analyzer.process(buffer)
        }

        // A loud bass tone: the low band goes up and the pars follow it.
        for _ in 0..<10 { try feed(frequency: 80, amplitude: 0.8) }
        #expect(analyzer.read().low > 0.5)
        var loud: [UInt8] = []
        for i in 1...20 { loud = runner.renderNow(time: 2 + Double(i) / 40, bands: analyzer.read())[1]! }

        // Treble only: the low band drops and so do the pars.
        for _ in 0..<10 { try feed(frequency: 6_000, amplitude: 0.8) }
        #expect(analyzer.read().low < 0.2)
        var quiet: [UInt8] = []
        for i in 1...40 { quiet = runner.renderNow(time: 3 + Double(i) / 40, bands: analyzer.read())[1]! }

        #expect(loud[0] > 150)
        #expect(quiet[0] < loud[0] / 2)
    }
}
