import Foundation

/// Runs a Foton show without Foton's editor: executors (Go, Back, Off, Flash, Swap, faders), grand master,
/// blackout, BPM and tap, speed master, live FX, presets, groups, the programmer and audio links.
/// It mirrors Foton's own playback rules (`ShowController` on the Mac) and builds the same `EngineInput`,
/// so `LightEngine` renders the same DMX on the iPad as on the Mac for the same state.
///
/// Not thread-safe: use it from one thread (the main thread). Frames are computed by `LightEngine` on its
/// own thread and sent by `OutputPump`; `tick` only hands the engine the current state.
public final class ShowRunner {
    public private(set) var show: Show
    public var grandMaster = 1.0
    public var blackout = false
    /// Scales every phaser and marker movement (1 = normal, 0…2).
    public var speedMaster = 1.0
    public var highlight = false
    public var liveFX = LiveFX()
    public private(set) var flashing: Set<UUID> = []
    public private(set) var swapping: UUID?
    public private(set) var flashPresets: Set<UUID> = []
    public private(set) var programmer = Programmer()
    /// Selected fixtures in selection order (drives chases and phaser spread).
    public private(set) var selectionOrder: [UUID] = []
    public private(set) var selectedListID: UUID?
    /// What the engine sent out last (set by the host from `LightEngine.latest`); cues fade from it.
    public var output: [Fixture] = []
    /// Output settings used instead of the show's (the iPad's own network), without touching the file.
    public var outputOverride: OutputSettings?
    /// Show edited at runtime (BPM, phasers started by cues): worth saving.
    public private(set) var hasChanges = false

    public private(set) var clock = EffectClock()
    private var tapTempo = TapTempo()
    private var playbacks: [UUID: Playback] = [:]
    private var nextPriority = 1
    private var flashStarted: Set<UUID> = []
    private var markerFade: (from: [UUID: SpatialSnapshot], to: [UUID: SpatialSnapshot], start: Double, fade: Double, delay: Double)?
    private var lastTick: Double?
    private var previousStates: [UUID: FixtureState] = [:]
    private var now = 0.0

    // Audio
    private var audioReactor = AudioReactor()
    public private(set) var audioOutput: AudioReactor.Output?
    public private(set) var audioHits: Set<AudioBand> = []
    public private(set) var lastBands = AudioBands()

    public init(show: Show = Show()) {
        self.show = show
        selectedListID = show.cueLists.first?.id
    }

    /// Replaces the show and starts from a clean runtime (nothing playing, empty programmer).
    public func load(_ newShow: Show) {
        show = newShow
        playbacks = [:]
        programmer.clear()
        selectionOrder = []
        flashing = []
        flashStarted = []
        swapping = nil
        flashPresets = []
        markerFade = nil
        output = []
        previousStates = [:]
        liveFX = LiveFX()
        audioReactor.reset()
        audioOutput = nil
        selectedListID = newShow.cueLists.first?.id
        hasChanges = false
    }

    public func markSaved() { hasChanges = false }

    public var selection: Set<UUID> { Set(selectionOrder) }
    public var bpm: Double { show.bpm }

    // MARK: - Engine

    /// Advances the clocks to `time` (seconds, monotonic), runs marker fades and audio links,
    /// and returns what the engine should render from now on.
    /// - Parameters:
    ///   - bands: live music analysis (nil = no audio source); `externalKick` comes from R3NE Bands.
    @discardableResult
    public func tick(time: Double, bands: AudioBands? = nil, externalKick: Bool? = nil) -> EngineInput {
        now = time
        clock.advance(by: min(max(time - (lastTick ?? time), 0), 0.25), speed: speedMaster, bpm: show.bpm)
        lastTick = time
        runMarkerFade(time: time)

        var audio: AudioReactor.Output?
        if let bands {
            lastBands = bands
            let out = audioReactor.step(bands: bands, links: show.audioLinks, groups: show.groups, time: time,
                                        externalKick: externalKick)
            audioHits = audioReactor.hits
            for list in out.go { go(list: list) }
            audio = show.audioLinks.isEmpty ? nil : out
        } else {
            lastBands = AudioBands()
            audioHits = []
        }
        audioOutput = audio
        return engineInput(time: time, audio: audio)
    }

    /// The engine input as of `time`, without advancing anything (the same snapshot Foton publishes).
    public func engineInput(time: Double, audio: AudioReactor.Output?) -> EngineInput {
        let mixing = LiveMix.playbacks(Array(playbacks.values), audio: audio, flashing: flashing, swapping: swapping)
        let pool = show.presetPool
        var input = EngineInput()
        input.refTime = time
        input.seconds = clock.seconds
        input.beats = clock.beats
        input.secondsRate = speedMaster
        input.beatsRate = speedMaster * show.bpm / 60
        input.fixtures = show.fixtures
        input.playbacks = mixing
        input.programmer = programmer
        input.presets = pool
        input.phasers = LiveMix.phasers(show.phasers, audio: audio)
        input.follows = show.follows
        input.patterns = show.patterns
        input.markers = show.markers
        input.audio = audio
        input.highlight = highlight ? selection : []
        input.flashValues = LiveMix.flashValues(flashPresets, pool: pool)
        input.liveFX = LiveMix.effects(liveFX, buildUp: nil, audioStrobe: audio?.strobe ?? false,
                                       blinder: audio?.blinder ?? false)
        input.grandMaster = grandMaster * (audio?.master ?? 1)
        input.blackout = blackout
        input.output = outputOverride ?? show.output
        return input
    }

    /// Renders one frame right here (tests, previews). Live output goes through `LightEngine` instead.
    public func renderNow(time: Double, bands: AudioBands? = nil) -> [Int: [UInt8]] {
        let input = tick(time: time, bands: bands)
        let frame = LightEngine.compute(input, time: time, seconds: input.seconds, beats: input.beats,
                                        previous: previousStates)
        output = frame.composed
        previousStates = Dictionary(frame.composed.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        return frame.frames
    }

    private func runMarkerFade(time: Double) {
        guard let mf = markerFade else { return }
        let x = mf.fade > 0 ? min(max((time - mf.start - mf.delay) / mf.fade, 0), 1) : (time - mf.start >= mf.delay ? 1 : 0)
        let p = x * x * (3 - 2 * x)
        for (id, target) in mf.to {
            guard let i = show.markers.firstIndex(where: { $0.id == id }), let from = mf.from[id] else { continue }
            show.markers[i].spatial = from.interpolated(to: target, p)
        }
        if x >= 1 { markerFade = nil }
    }

    // MARK: - Executors

    /// Cue list by 1-based executor number (selected list if nil).
    public func listID(number: Int?) -> UUID? {
        guard let number else { return selectedListID ?? show.cueLists.first?.id }
        return show.cueLists.indices.contains(number - 1) ? show.cueLists[number - 1].id : nil
    }

    public func cueIndex(of listID: UUID) -> Int? { playbacks[listID]?.cueIndex }
    public func level(of listID: UUID) -> Double { playbacks[listID]?.level ?? 1 }

    public func setLevel(of listID: UUID, _ value: Double) {
        playbacks[listID, default: Playback(listID: listID)].level = min(max(value, 0), 1)
    }

    /// Starts cue `index` of a list (same rules as Foton: tracking, presets resolved, markers and phasers).
    public func fire(list listID: UUID, index: Int, fadeOverride: Double? = nil) {
        guard let list = show.cueLists.first(where: { $0.id == listID }), list.cues.indices.contains(index) else { return }
        var cue = list.cues[index]
        if let fadeOverride {
            cue.fade = fadeOverride
            cue.delay = 0
            cue.spread = 0
            cue.featureTiming = [:]
        }
        let modes = show.modes
        let target = LiveMix.target(of: list, upTo: index, show: show)
        let visible = Dictionary(output.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        nextPriority += 1
        playbacks[listID, default: Playback(listID: listID)]
            .go(to: index, cue: cue, target: target, visible: visible, modes: modes, time: now, priority: nextPriority)

        let markers = list.trackedMarkers(upTo: index)
        if !markers.isEmpty {
            let current = Dictionary(show.markers.map { ($0.id, $0.spatial) }, uniquingKeysWith: { a, _ in a })
            let timing = cue.timing(for: .position)
            markerFade = (current, markers, now, timing.fade, timing.delay)
        }
        let phasers = list.phaserStates(upTo: index, show.phasers)
        if phasers != show.phasers { show.phasers = phasers }
        selectedListID = listID
    }

    public func go(list id: UUID?) {
        guard let list = list(id), !list.cues.isEmpty else { return }
        let next = playbacks[list.id]?.cueIndex.map { ($0 + 1) % list.cues.count } ?? 0
        fire(list: list.id, index: next)
    }

    public func back(list id: UUID?) {
        guard let list = list(id), let index = playbacks[list.id]?.cueIndex, index > 0 else { return }
        fire(list: list.id, index: index - 1)
    }

    public func off(list id: UUID?) {
        guard let list = list(id) else { return }
        playbacks[list.id]?.release()
        let phasers = list.phaserStatesAfterOff(show.phasers)
        if phasers != show.phasers { show.phasers = phasers }
    }

    public func setFlash(_ id: UUID, _ on: Bool) {
        if on {
            guard !flashing.contains(id) else { return }
            flashing.insert(id)
            if cueIndex(of: id) == nil, let list = list(id), !list.cues.isEmpty {
                fire(list: id, index: 0, fadeOverride: 0)
                flashStarted.insert(id)
            }
        } else {
            flashing.remove(id)
            if flashStarted.remove(id) != nil { off(list: id) }
        }
    }

    public func setSwap(_ id: UUID, _ on: Bool) {
        setFlash(id, on)
        if on {
            swapping = id
        } else if swapping == id {
            swapping = nil
        }
    }

    public func setFlashPreset(_ id: UUID, _ on: Bool) {
        if on { flashPresets.insert(id) } else { flashPresets.remove(id) }
    }

    private func list(_ id: UUID?) -> CueList? {
        let wanted = id ?? selectedListID
        return show.cueLists.first { $0.id == wanted } ?? (id == nil ? show.cueLists.first : nil)
    }

    // MARK: - Tempo

    public func tap() {
        if let bpm = tapTempo.tap(at: now) {
            show.bpm = (bpm * 10).rounded() / 10
            hasChanges = true
        }
        clock.alignBeat()
    }

    public func setBPM(_ bpm: Double) {
        guard bpm.isFinite else { return }
        show.bpm = min(max(bpm, TapTempo.range.lowerBound), TapTempo.range.upperBound)
        hasChanges = true
    }

    /// Adopts an external tempo (Ableton Link session) without marking the show as edited.
    public func followTempo(_ bpm: Double) {
        guard bpm.isFinite else { return }
        show.bpm = min(max(bpm, TapTempo.range.lowerBound), TapTempo.range.upperBound)
    }

    /// Locks the beat clock to an external beat (Ableton Link), keeping the phase within a bar.
    public func lockBeat(_ beat: Double, quantum: Double = 4) {
        clock.lock(toBeat: beat, quantum: quantum)
    }

    public var beatPhase: Double { clock.beats - clock.beats.rounded(.down) }

    // MARK: - Programmer, groups and presets

    public func select(_ ids: [UUID], add: Bool = false) {
        let existing = Set(show.fixtures.map(\.id))
        let ids = ids.filter(existing.contains)
        if add {
            selectionOrder += ids.filter { !selectionOrder.contains($0) }
        } else {
            selectionOrder = ids
        }
    }

    public func selectGroup(_ id: UUID, additive: Bool = false) {
        guard let group = show.groups.first(where: { $0.id == id }) else { return }
        select(group.fixtureIDs, add: additive)
    }

    public func setIntensity(of id: UUID, _ value: Double) {
        guard show.fixtures.contains(where: { $0.id == id }) else { return }
        programmer[id].values[.intensity] = min(max(value, 0), 1)
    }

    /// Edits the programmer for every selected fixture.
    public func program(_ change: (inout ProgrammerValues, Fixture) -> Void) {
        let selected = selection
        for f in show.fixtures where selected.contains(f.id) {
            var values = programmer[f.id]
            change(&values, f)
            programmer[f.id] = values
        }
    }

    public func clearProgrammer() { programmer.clear() }

    /// Puts a reference to the preset in the programmer for the selected fixtures it contains.
    public func applyPreset(_ id: UUID) {
        guard let preset = show.presets.first(where: { $0.id == id }) else { return }
        program { p, f in
            guard preset.values[f.id] != nil else { return }
            p.remove(preset.feature, mode: f.mode)
            p.presets[preset.feature] = preset.id
        }
    }

    public func setSelectionColor(_ color: RGB, useWhite: Bool) {
        program { p, f in
            if f.mode.has(.red) {
                if useWhite && f.mode.has(.white) {
                    let (rgb, white) = color.withWhiteExtracted
                    p.values[.red] = rgb.r
                    p.values[.green] = rgb.g
                    p.values[.blue] = rgb.b
                    p.values[.white] = white
                } else {
                    p.values[.red] = color.r
                    p.values[.green] = color.g
                    p.values[.blue] = color.b
                    if f.mode.has(.white) { p.values[.white] = 0 }
                }
            }
            if f.mode.has(.cyan) {
                p.values[.cyan] = 1 - color.r
                p.values[.magenta] = 1 - color.g
                p.values[.yellow] = 1 - color.b
            }
        }
    }

    public func isPresetActive(_ id: UUID, feature: FeatureGroup) -> Bool {
        programmer.entries.values.contains { $0.presets[feature] == id }
    }

    // MARK: - Remote actions

    /// Runs the same actions Foton takes from OSC, MIDI or Companion (the iPad's controls send these).
    public func perform(_ action: RemoteAction) {
        switch action {
        case .go(let list): go(list: listID(number: list))
        case .back(let list): back(list: listID(number: list))
        case .off(let list): off(list: listID(number: list))
        case .gotoCue(let number, let list):
            guard let id = listID(number: list), let index = self.list(id)?.index(ofNumber: number) else { return }
            fire(list: id, index: index)
        case .clear: clearProgrammer()
        case .tap: tap()
        case .setBPM(let bpm): setBPM(bpm)
        case .blackout(let on): blackout = on ?? !blackout
        case .highlight(let on): highlight = on ?? !highlight
        case .master(let level): grandMaster = min(max(level, 0), 1)
        case .level(let list, let level):
            if let id = listID(number: list) { setLevel(of: id, level) }
        case .preset(let feature, let number):
            guard let group = FeatureGroup(number: feature) else { return }
            let pool = show.presets(for: group)
            if pool.indices.contains(number - 1) { applyPreset(pool[number - 1].id) }
        case .group(let n):
            if show.groups.indices.contains(n - 1) { selectGroup(show.groups[n - 1].id) }
        case .flash(let list, let on):
            if let id = listID(number: list) { setFlash(id, on) }
        case .swap(let list, let on):
            if let id = listID(number: list) { setSwap(id, on) }
        case .strobe(let division): liveFX.strobe = division
        case .blinder(let on): liveFX.blinder = on ?? !liveFX.blinder
        case .chase(let division):
            liveFX.chase = division
            liveFX.chaseFixtures = division == nil ? [] : selectionOrder
        case .pulse(let division): liveFX.pulse = division
        case .sparkle(let division): liveFX.sparkle = division
        case .kill(let on): liveFX.kill = on ?? !liveFX.kill
        case .colorFlash(let color): liveFX.colorFlash = color
        case .fxOff:
            let duty = liveFX.strobeDuty
            liveFX = LiveFX()
            liveFX.strobeDuty = duty
        case .speed(let value): speedMaster = min(max(value, 0), 2)
        case .fixtureLevel(let number, let level):
            if let f = show.fixtures.first(where: { $0.number == number }) { setIntensity(of: f.id, level) }
        case .selectFixture(let number, let add):
            guard let f = show.fixtures.first(where: { $0.number == number }) else { return }
            if add, selectionOrder.contains(f.id) {
                selectionOrder.removeAll { $0 == f.id }
            } else {
                select([f.id], add: add)
            }
        case .selectNone: selectionOrder = []
        case .color(let r, let g, let b, let useWhite): setSelectionColor(RGB(r, g, b), useWhite: useWhite)
        case .param(let id, let value): setParam(id, value)
        case .nudge(let pan, let tilt): nudgeSelected(pan: pan, tilt: tilt)
        case .position(let pan, let tilt): positionSelected(pan: pan, tilt: tilt)
        case .mirror(let pan, let tilt):
            mirrorPan = pan
            mirrorTilt = tilt
        // Editing the show (store, command line) stays in Foton on the Mac.
        case .command, .storePreset, .subscribe, .ping: break
        }
    }

    // MARK: - Editing (phasers, pixel patterns, patch)

    /// Bumps on every edit made here, so views that list phasers, patterns or the patch refresh.
    public private(set) var revision = 0

    /// Changes the show live (the engine picks it up on the next frame) and marks it for saving.
    public func edit(_ change: (inout Show) -> Void) {
        change(&show)
        hasChanges = true
        revision &+= 1
    }

    /// Selected fixtures in selection order.
    public var selectedFixtures: [Fixture] {
        let byID = Dictionary(show.fixtures.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return selectionOrder.compactMap { byID[$0] }
    }

    /// New phaser on the selection (in selection order), like Foton's «Nuevo». Nil when nothing fits.
    @discardableResult
    public func addPhaser(_ attribute: PhaserAttribute) -> UUID? {
        let ids = selectedFixtures.filter { !attribute.needsMovingHead || $0.profile.isMovingHead }.map(\.id)
        guard !ids.isEmpty else { return nil }
        var phaser = Phaser(name: "\(attribute.rawValue) \(show.phasers.count + 1)", fixtureIDs: ids, attribute: attribute)
        if attribute == .targetCircle { phaser.marker = Marker.mainID }
        edit { $0.phasers.append(phaser) }
        return phaser.id
    }

    public func updatePhaser(_ id: UUID, _ change: (inout Phaser) -> Void) {
        edit { show in
            guard let i = show.phasers.firstIndex(where: { $0.id == id }) else { return }
            change(&show.phasers[i])
        }
    }

    public func deletePhaser(_ id: UUID) { edit { $0.phasers.removeAll { $0.id == id } } }

    public func stopAllPhasers() {
        edit { show in for i in show.phasers.indices { show.phasers[i].running = false } }
    }

    /// New pixel pattern over the selection (in selection order).
    @discardableResult
    public func addPattern(_ kind: PixelPatternKind) -> UUID? {
        let ids = selectionOrder
        guard !ids.isEmpty else { return nil }
        let effect = PixelEffect(name: "\(kind.rawValue) \(show.patterns.count + 1)", fixtureIDs: ids, pattern: kind)
        edit { $0.patterns.append(effect) }
        return effect.id
    }

    public func updatePattern(_ id: UUID, _ change: (inout PixelEffect) -> Void) {
        edit { show in
            guard let i = show.patterns.firstIndex(where: { $0.id == id }) else { return }
            change(&show.patterns[i])
        }
    }

    public func deletePattern(_ id: UUID) { edit { $0.patterns.removeAll { $0.id == id } } }

    /// Fixtures of `ids` reordered by position (front view; the iPad has no 3D viewer).
    public func ordered(_ ids: [UUID], by order: FixtureOrder) -> [UUID] {
        let fixtures = ids.compactMap { id in show.fixtures.first { $0.id == id } }
        return order.apply(to: fixtures, viewer: nil)
    }

    /// Moves fixtures to new universe/address pairs in one edit; addresses are clamped so the footprint fits.
    public func repatch(_ moves: [UUID: (universe: Int, address: Int)]) {
        edit { show in
            for i in show.fixtures.indices {
                guard let move = moves[show.fixtures[i].id] else { continue }
                let footprint = show.fixtures[i].footprint
                show.fixtures[i].universe = max(1, move.universe)
                show.fixtures[i].address = min(max(1, move.address), max(1, 513 - footprint))
            }
        }
    }

    /// Patches `ids` in order from `universe`, forward only, into the first free blocks (spilling into the next universes).
    public func autoPatch(_ ids: [UUID], universe: Int) {
        let fixtures = ids.compactMap { id in show.fixtures.first { $0.id == id } }
        guard !fixtures.isEmpty else { return }
        var probe = show
        probe.fixtures.removeAll { ids.contains($0.id) }
        let slots = probe.forwardPatch(footprints: fixtures.map(\.footprint), from: max(1, universe))
        var moves: [UUID: (universe: Int, address: Int)] = [:]
        for (f, slot) in zip(fixtures, slots) { moves[f.id] = slot }
        repatch(moves)
    }

    /// Unpatches `ids` (universe and address 0): they stay in the show but send nothing.
    public func unpatch(_ ids: [UUID]) {
        edit { show in
            for i in show.fixtures.indices where ids.contains(show.fixtures[i].id) {
                show.fixtures[i].universe = 0
                show.fixtures[i].address = 0
            }
        }
    }

    // MARK: - Positions (XY pad, gamepad sticks)

    /// Symmetric programming: the left half of the selection moves as the mirror image (same as Foton).
    public var mirrorPan = false
    public var mirrorTilt = false

    private var mirroredSelection: Set<UUID> {
        guard mirrorPan || mirrorTilt else { return [] }
        let selected = selection
        return Symmetry.mirroredSide(show.fixtures.filter { selected.contains($0.id) && $0.profile.isMovingHead })
    }

    /// Moves the selected heads by a pan/tilt delta in degrees, keeping their spread. Stops following.
    public func nudgeSelected(pan dp: Double, tilt dt: Double) {
        let mirrored = mirroredSelection
        let live = Dictionary(output.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        program { p, f in
            guard f.profile.isMovingHead else { return }
            let d = Symmetry.apply(pan: dp, tilt: dt, mirrored: mirrored.contains(f.id),
                                   mirrorPan: mirrorPan, mirrorTilt: mirrorTilt)
            let hp = f.profile.panRange / 2, ht = f.profile.tiltRange / 2
            let pan = p.pan ?? live[f.id]?.pan ?? f.state.pan
            let tilt = p.tilt ?? live[f.id]?.tilt ?? f.state.tilt
            p.pan = min(max(pan + d.pan, -hp), hp)
            p.tilt = min(max(tilt + d.tilt, -ht), ht)
            p.follow = Follow.none
        }
    }

    /// Puts every selected head at the same pan/tilt (degrees from center); mirrored ones at its mirror image.
    public func positionSelected(pan: Double, tilt: Double) {
        let mirrored = mirroredSelection
        program { p, f in
            guard f.profile.isMovingHead else { return }
            let v = Symmetry.apply(pan: pan, tilt: tilt, mirrored: mirrored.contains(f.id),
                                   mirrorPan: mirrorPan, mirrorTilt: mirrorTilt)
            let hp = f.profile.panRange / 2, ht = f.profile.tiltRange / 2
            p.pan = min(max(v.pan, -hp), hp)
            p.tilt = min(max(v.tilt, -ht), ht)
            p.follow = Follow.none
        }
    }

    /// Dimmer and color/beam channels of the selection by the remote's ids (`k:<kind>`).
    private func setParam(_ id: String, _ value: Double) {
        guard id.hasPrefix("k:"), let kind = ChannelKind(rawValue: String(id.dropFirst(2))) else { return }
        let v = min(max(value, 0), 1)
        program { p, f in
            if f.mode.has(kind) { p.values[kind] = v }
        }
    }

    // MARK: - Status for the controls

    /// The same snapshot Foton sends as OSC feedback, so the iPad's controls show the local show.
    public func status(showName: String) -> RemoteStatus {
        var s = RemoteStatus()
        s.show = showName
        s.bpm = show.bpm
        s.master = grandMaster
        s.blackout = blackout
        s.highlight = highlight
        s.mirrorPan = mirrorPan
        s.mirrorTilt = mirrorTilt
        s.programmer = programmer.fixtureCount
        s.strobe = liveFX.strobe?.rawValue ?? 0
        s.chase = liveFX.chase?.rawValue ?? 0
        s.blinder = liveFX.blinder
        s.selectedList = (show.cueLists.firstIndex { $0.id == selectedListID } ?? 0) + 1
        s.executors = show.cueLists.map { list in
            let index = cueIndex(of: list.id)
            let cue = index.flatMap { list.cues.indices.contains($0) ? list.cues[$0] : nil }
            return RemoteStatus.Executor(name: list.name, cueNumber: cue?.numberText ?? "", cueName: cue?.name ?? "",
                                         level: level(of: list.id), active: index != nil, flash: flashing.contains(list.id))
        }
        s.speed = speedMaster
        let existing = Set(show.fixtures.map(\.id))
        let selected = selection
        s.groups = show.groups.map { g in
            let members = Set(g.fixtureIDs).intersection(existing)
            return RemoteStatus.Item(name: g.name, active: !members.isEmpty && members == selected)
        }
        let live = Dictionary(output.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        s.fixtures = show.fixtures.filter { $0.number > 0 }.sorted { $0.number < $1.number }.map { f in
            let out = live[f.id] ?? f
            return RemoteStatus.Fixture(number: f.number, name: f.name, level: (out.state[.intensity] * 100).rounded() / 100,
                                        programmed: programmer[f.id].values[.intensity] != nil,
                                        x: f.position.x, z: f.position.z, selected: selected.contains(f.id),
                                        color: Self.planColor(out))
        }
        let venue = show.venue
        s.venue = [venue.centerX, venue.centerZ, venue.width, venue.depth]
        let chosen = selectionOrder.compactMap { id in show.fixtures.first { $0.id == id } }
        s.selectionCount = chosen.count
        s.selectionTitle = chosen.count == 1 ? chosen[0].name : chosen.isEmpty ? "" : "\(chosen.count) luminarias"
        if let first = chosen.first {
            let shown = live[first.id] ?? first
            if first.mode.has(.red) {
                s.selectionColor = [shown.state[.red], shown.state[.green], shown.state[.blue]].map { min(max($0, 0), 1) }
            }
            s.params = Self.params(for: first, shown: shown, held: programmer[first.id])
        }
        s.presets = FeatureGroup.allCases.map { feature in
            show.presets(for: feature).map { p in RemoteStatus.Item(name: p.name, active: isPresetActive(p.id, feature: feature)) }
        }
        return s
    }

    /// Dimmer and the continuous channels of the first selected fixture, for the iPad's selection faders.
    static func params(for f: Fixture, shown: Fixture, held: FixtureValues) -> [RemoteStatus.Param] {
        var seen = Set<ChannelKind>()
        var out: [RemoteStatus.Param] = []
        for channel in f.mode.channels where channel.fineLevel == 0 && (channel.kind == .intensity || channel.kind.isColor) {
            guard seen.insert(channel.kind).inserted else { continue }
            let v = shown.state[channel.kind]
            out.append(RemoteStatus.Param(id: "k:\(channel.kind.rawValue)", label: channel.kind.label,
                                          group: channel.kind == .intensity ? "Dimmer" : "Color", value: v,
                                          display: "\(Int((v * 100).rounded()))%",
                                          programmed: held.values[channel.kind] != nil))
        }
        return out
    }

    static func planColor(_ f: Fixture) -> Int {
        guard f.mode.has(.red) || f.mode.has(.cyan) else { return 0xFFE6B3 }
        func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return byte(f.state[.red]) << 16 | byte(f.state[.green]) << 8 | byte(f.state[.blue])
    }
}
