import AppKit
import FotonCore
import Observation
import UniformTypeIdentifiers

/// App state: the show, the selection and the DMX output loop.
@MainActor @Observable
final class ShowController {
    /// The show lives in unobserved storage so the 40 Hz engine doesn't redraw the whole UI.
    /// Edits made through `show` bump `structureRevision` (everything that reads `show` updates);
    /// the engine writes `storage` directly and bumps `liveRevision` at `uiRate`, which only the
    /// views that animate (plan, inspector) observe.
    @ObservationIgnored private var storage = Show()
    private(set) var structureRevision = 0
    private(set) var liveRevision = 0
    @ObservationIgnored private var liveTicks = 0

    var show: Show {
        get {
            _ = structureRevision
            return storage
        }
        set {
            storage = newValue
            structureRevision &+= 1
        }
    }

    var selection: Set<UUID> = [] {
        didSet { syncSelectionOrder() }
    }
    /// Selection in the order fixtures were picked; drives phaser spread and groups.
    private(set) var selectionOrder: [UUID] = []

    /// Operator edits on top of playback, until Clear.
    @ObservationIgnored private var programmerStorage = Programmer()
    var programmer: Programmer {
        _ = structureRevision
        return programmerStorage
    }

    /// What goes out: playback → programmer → aiming → phasers. Recomputed every engine frame.
    @ObservationIgnored private(set) var outputFixtures: [Fixture] = []
    @ObservationIgnored private var lastStructureRevision = 0
    /// Last camera of the 3D view, for "as seen from the viewer" ordering. Starts at the default camera.
    @ObservationIgnored var viewer = ViewerFrame.looking(from: SIMD3(0, 6, 16), at: SIMD3(0, 2, 0))

    /// `outputFixtures` for SwiftUI views that animate.
    var liveFixtures: [Fixture] {
        _ = liveRevision
        return outputFixtures
    }
    var grandMaster = 1.0
    var blackout = false
    /// Last rendered frames, for the DMX monitor.
    private(set) var frames: [Int: [UInt8]] = [:]
    private(set) var outputError: String?
    var fileURL: URL?

    /// Center of the running target effect; `show.target` is the moving point.
    var effectCenter = Vec3(0, 1.2, 0)

    /// Cue playback: the cue last fired and the running transition.
    var currentCueID: UUID?
    var defaultFadeTime = 2.0
    private(set) var activeFade: CueFade?
    private(set) var fadeProgress = 1.0
    @ObservationIgnored private var fadeStart = Date()

    @ObservationIgnored private let output = DMXOutput()
    @ObservationIgnored private let outputQueue = DispatchQueue(label: "foton.dmx-output")
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let startTime = Date()

    static let frameRate = 40.0
    /// How often animating views refresh while the engine is moving things.
    static let uiRate = 20.0

    init() {
        loadDemo()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / Self.frameRate, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    var allProfiles: [FixtureProfile] {
        var seen = Set<String>()
        return (BuiltInLibrary.profiles + show.library).filter { seen.insert($0.id).inserted }
    }

    var selectedFixtures: [Fixture] {
        let fixtures = show.fixtures
        return selectionOrder.compactMap { id in fixtures.first { $0.id == id } }
    }

    private func syncSelectionOrder() {
        var order = selectionOrder.filter { selection.contains($0) }
        let added = selection.subtracting(order)
        order += storage.fixtures.map(\.id).filter { added.contains($0) }
        if order != selectionOrder { selectionOrder = order }
    }

    // MARK: - Engine

    private func tick() {
        var moved = false
        var fadeEnded = false
        if let fade = activeFade {
            let t = fade.progress(elapsed: Date().timeIntervalSince(fadeStart))
            if let spatial = fade.apply(progress: t, to: &storage.fixtures) { applySpatial(spatial) }
            moved = true
            if t >= 1 {
                activeFade = nil
                fadeProgress = 1
                fadeEnded = true
            }
        }
        if storage.effect != .none {
            let offset = storage.effect.offset(time: Date().timeIntervalSince(startTime),
                                               radius: storage.effectRadius, speed: storage.effectSpeed)
            storage.target = Vec3(effectCenter.simd + offset)
            moved = true
        }
        // Keep playback followers' stored pan/tilt current so cue fades start where the heads really are.
        for i in storage.fixtures.indices where storage.fixtures[i].followsTarget {
            _ = aimStorage(i, at: storage.target)
        }
        let previous = Dictionary(outputFixtures.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        let composed = Composer.compose(base: storage.fixtures, programmer: programmerStorage, phasers: storage.phasers,
                                        target: storage.target, time: Date().timeIntervalSince(startTime), previous: previous)
        moved = composed != outputFixtures || moved
        outputFixtures = composed
        let rendered = DMXRenderer.render(composed, grandMaster: grandMaster, blackout: blackout)

        liveTicks &+= 1
        let uiFrame = liveTicks % max(Int(Self.frameRate / Self.uiRate), 1) == 0
        let edited = structureRevision != lastStructureRevision
        lastStructureRevision = structureRevision
        if fadeEnded {
            structureRevision &+= 1 // fades can change follow flags and effect settings shown in the bars
        } else if moved && (uiFrame || edited) {
            liveRevision &+= 1
            if let fade = activeFade { fadeProgress = fade.progress(elapsed: Date().timeIntervalSince(fadeStart)) }
        }
        if uiFrame { frames = rendered }
        let settings = storage.output
        let output = output
        outputQueue.async { [weak self] in
            output.send(frames: rendered, settings: settings)
            let error = output.lastError
            DispatchQueue.main.async {
                if self?.outputError != error { self?.outputError = error }
            }
        }
    }

    // MARK: - Editing

    /// Applies `change` to every selected fixture.
    func updateSelected(_ change: (inout Fixture) -> Void) {
        for i in storage.fixtures.indices where selection.contains(storage.fixtures[i].id) {
            change(&storage.fixtures[i])
        }
        structureRevision &+= 1
    }

    func update(_ id: UUID, _ change: (inout Fixture) -> Void) {
        guard let i = storage.fixtures.firstIndex(where: { $0.id == id }) else { return }
        change(&storage.fixtures[i])
        structureRevision &+= 1
    }

    func addFixtures(profile: FixtureProfile, modeIndex: Int, count: Int, universe: Int, startAddress: Int?,
                     namePrefix: String, spacing: Double, height: Double) {
        var added: [UUID] = []
        let footprint = profile.modes[modeIndex].channels.count
        let startX = -Double(count - 1) * spacing / 2
        let existing = show.fixtures.filter { $0.profile.id == profile.id }.count
        var nextAddress = startAddress
        for n in 0..<count {
            guard let address = nextAddress ?? show.nextFreeAddress(universe: universe, footprint: footprint) else { break }
            var f = Fixture(name: "\(namePrefix) \(existing + n + 1)", profile: profile, modeIndex: modeIndex,
                            universe: universe, address: address,
                            position: Vec3(startX + Double(n) * spacing, height, 0))
            if height < 0.5 { f.rotation = Vec3(0, 0, 180) } // on the floor, beam up
            show.fixtures.append(f)
            added.append(f.id)
            nextAddress = startAddress != nil ? address + footprint : nil
        }
        if !show.library.contains(where: { $0.id == profile.id }), !BuiltInLibrary.profiles.contains(profile) {
            show.library.append(profile)
        }
        selection = Set(added)
    }

    func deleteSelected() {
        show.fixtures.removeAll { selection.contains($0.id) }
        selection = []
    }

    func duplicateSelected() {
        var copies: [UUID] = []
        for f in selectedFixtures {
            var copy = f
            copy.id = UUID()
            copy.name = f.name + " copia"
            copy.position.x += 0.5
            if let a = show.nextFreeAddress(universe: f.universe, footprint: f.footprint) { copy.address = a }
            show.fixtures.append(copy)
            copies.append(copy.id)
        }
        selection = Set(copies)
    }

    // MARK: - Spatial

    /// Aims without notifying observers; returns whether pan/tilt changed.
    private func aimStorage(_ i: Int, at target: Vec3) -> Bool {
        guard let angles = Spatial.aim(storage.fixtures[i], at: target) else { return false }
        let state = storage.fixtures[i].state
        guard abs(state.pan - angles.pan) > 1e-6 || abs(state.tilt - angles.tilt) > 1e-6 else { return false }
        storage.fixtures[i].state.pan = angles.pan
        storage.fixtures[i].state.tilt = angles.tilt
        return true
    }

    /// One-shot aim of the selection at `target` (stored in the programmer, stops following).
    func aimSelected(at target: Vec3) {
        program { p, f in
            var current = f
            if let shown = self.programmedFixture(f.id) { current.state = shown.state }
            guard let angles = Spatial.aim(current, at: target) else { return }
            p.pan = angles.pan
            p.tilt = angles.tilt
            p.followsTarget = false
        }
    }

    /// Makes the selection follow the spatial target (in the programmer).
    func followSelected() {
        program { p, f in
            guard f.profile.isMovingHead else { return }
            p.pan = nil
            p.tilt = nil
            p.followsTarget = true
        }
    }

    // MARK: - Programmer

    /// Edits the programmer for every selected fixture.
    func program(_ change: (inout ProgrammerValues, Fixture) -> Void) {
        for f in storage.fixtures where selection.contains(f.id) {
            var values = programmerStorage[f.id]
            change(&values, f)
            programmerStorage[f.id] = values
        }
        structureRevision &+= 1
    }

    func clearProgrammer() {
        programmerStorage.clear()
        structureRevision &+= 1
    }

    /// Playback + programmer for one fixture, with live pan/tilt while it follows the target.
    func programmedFixture(_ id: UUID) -> Fixture? {
        _ = structureRevision
        guard let base = storage.fixtures.first(where: { $0.id == id }) else { return nil }
        var f = programmerStorage.applied(to: base)
        if f.followsTarget, let live = outputFixtures.first(where: { $0.id == id }) {
            f.state.pan = live.state.pan
            f.state.tilt = live.state.tilt
        }
        return f
    }

    /// Merges programmer values into playback for `ids` (all if nil), clears them from the programmer
    /// and returns the merged fixtures. Used when storing, so what you see is what gets recorded.
    private func bakeProgrammer(_ ids: Set<UUID>?) -> [Fixture] {
        for i in storage.fixtures.indices where ids?.contains(storage.fixtures[i].id) ?? true {
            storage.fixtures[i] = programmerStorage.applied(to: storage.fixtures[i])
        }
        if let ids { programmerStorage.clear(ids) } else { programmerStorage.clear() }
        structureRevision &+= 1
        return storage.fixtures
    }

    // MARK: - Ordering

    /// Reorders the current selection spatially (drives phaser spread and new groups).
    func orderSelection(_ order: FixtureOrder) {
        let fixtures = selectedFixtures
        guard fixtures.count > 1 else { return }
        selectionOrder = order.apply(to: fixtures, viewer: viewer)
    }

    func orderPhaser(_ id: UUID, _ order: FixtureOrder) {
        guard let phaser = show.phasers.first(where: { $0.id == id }) else { return }
        let fixtures = phaser.fixtureIDs.compactMap { fid in storage.fixtures.first { $0.id == fid } }
        updatePhaser(id) { $0.fixtureIDs = order.apply(to: fixtures, viewer: viewer) }
    }

    func orderGroup(_ id: UUID, _ order: FixtureOrder) {
        guard let i = show.groups.firstIndex(where: { $0.id == id }) else { return }
        let fixtures = show.groups[i].fixtureIDs.compactMap { fid in storage.fixtures.first { $0.id == fid } }
        show.groups[i].fixtureIDs = order.apply(to: fixtures, viewer: viewer)
    }

    // MARK: - Groups

    func storeGroup() {
        guard !selectionOrder.isEmpty else { return }
        show.groups.append(FixtureGroup(name: "Grupo \(show.groups.count + 1)", fixtureIDs: selectionOrder))
    }

    func selectGroup(_ id: UUID, additive: Bool) {
        guard let group = show.groups.first(where: { $0.id == id }) else { return }
        let existing = Set(storage.fixtures.map(\.id))
        let ids = group.fixtureIDs.filter(existing.contains)
        if additive {
            let order = selectionOrder + ids.filter { !selection.contains($0) }
            selection.formUnion(ids)
            selectionOrder = order
        } else {
            selection = Set(ids)
            selectionOrder = ids
        }
    }

    func updateGroup(_ id: UUID) {
        guard let i = show.groups.firstIndex(where: { $0.id == id }), !selectionOrder.isEmpty else { return }
        show.groups[i].fixtureIDs = selectionOrder
    }

    func renameGroup(_ id: UUID, to name: String) {
        guard let i = show.groups.firstIndex(where: { $0.id == id }) else { return }
        show.groups[i].name = name
    }

    func deleteGroup(_ id: UUID) {
        show.groups.removeAll { $0.id == id }
    }

    // MARK: - Phasers

    /// New phaser on the current selection (in selection order).
    func addPhaser(_ attribute: PhaserAttribute) {
        let ids = selectedFixtures.filter { !attribute.needsMovingHead || $0.profile.isMovingHead }.map(\.id)
        guard !ids.isEmpty else { return }
        show.phasers.append(Phaser(name: "\(attribute.rawValue) \(show.phasers.count + 1)", fixtureIDs: ids, attribute: attribute))
    }

    func updatePhaser(_ id: UUID, _ change: (inout Phaser) -> Void) {
        guard let i = show.phasers.firstIndex(where: { $0.id == id }) else { return }
        change(&show.phasers[i])
    }

    func phaserUseSelection(_ id: UUID) {
        let ids = selectedFixtures.map(\.id)
        guard !ids.isEmpty else { return }
        updatePhaser(id) { $0.fixtureIDs = ids }
    }

    func deletePhaser(_ id: UUID) {
        show.phasers.removeAll { $0.id == id }
    }

    func stopAllPhasers() {
        for i in show.phasers.indices { show.phasers[i].running = false }
    }

    private var runningPhaserIDs: [UUID]? {
        let running = storage.phasers.filter(\.running).map(\.id)
        return running.isEmpty ? nil : running
    }

    /// Moves the target (and the effect center) to a new point; followers update on the next tick.
    func setTarget(_ target: Vec3) {
        effectCenter = target
        if show.effect == .none { show.target = target }
    }

    // MARK: - Cues

    var cueList: [Cue] { show.cues.filter { !$0.isPreset } }
    var presets: [Cue] { show.cues.filter(\.isPreset) }

    var currentSpatial: SpatialSnapshot {
        SpatialSnapshot(center: effectCenter, effect: show.effect, radius: show.effectRadius, speed: show.effectSpeed)
    }

    /// Writes straight to storage: called by the engine every frame during spatial fades.
    private func applySpatial(_ s: SpatialSnapshot) {
        if effectCenter != s.center { effectCenter = s.center }
        storage.effect = s.effect
        storage.effectRadius = s.radius
        storage.effectSpeed = s.speed
        if s.effect == .none { storage.target = s.center }
    }

    /// Records every fixture plus the spatial target as a new cue after the current one.
    func recordCue() {
        let cue = Cue.record(name: "Cue \(cueList.count + 1)", fadeTime: defaultFadeTime,
                             fixtures: bakeProgrammer(nil), spatial: currentSpatial, phasers: runningPhaserIDs)
        let insertAt = currentCueID.flatMap { id in show.cues.firstIndex { $0.id == id } }.map { $0 + 1 } ?? show.cues.count
        show.cues.insert(cue, at: insertAt)
        currentCueID = cue.id
    }

    /// Records only the selected fixtures as a preset (no spatial data).
    func recordPreset() {
        guard !selection.isEmpty else { return }
        let cue = Cue.record(name: "Preset \(presets.count + 1)", fadeTime: defaultFadeTime,
                             fixtures: bakeProgrammer(selection), only: selection, spatial: nil)
        show.cues.append(cue)
    }

    /// Re-records a cue with the current look, keeping its name, fade and fixture set.
    func updateCue(_ id: UUID) {
        guard let i = show.cues.firstIndex(where: { $0.id == id }) else { return }
        let old = show.cues[i]
        let scope = old.isPreset ? Set(old.entries.map(\.fixtureID)) : nil
        var cue = Cue.record(name: old.name, fadeTime: old.fadeTime, fixtures: bakeProgrammer(scope),
                             only: scope, spatial: old.isPreset ? nil : currentSpatial,
                             phasers: old.isPreset ? nil : runningPhaserIDs)
        cue.id = old.id
        show.cues[i] = cue
    }

    func fire(_ id: UUID, fadeOverride: Double? = nil) {
        guard var cue = show.cues.first(where: { $0.id == id }) else { return }
        if let fadeOverride { cue.fadeTime = fadeOverride }
        activeFade = CueFade(cue: cue, fixtures: storage.fixtures, spatial: currentSpatial)
        if let running = cue.phasers.map(Set.init) {
            for i in storage.phasers.indices { storage.phasers[i].running = running.contains(storage.phasers[i].id) }
        }
        fadeStart = Date()
        fadeProgress = 0
        structureRevision &+= 1
        if !cue.isPreset { currentCueID = cue.id }
        tick()
    }

    func go() {
        let list = cueList
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == currentCueID }.map { ($0 + 1) % list.count } ?? 0
        fire(list[index].id)
    }

    func back() {
        let list = cueList
        guard let index = list.firstIndex(where: { $0.id == currentCueID }), index > 0 else { return }
        fire(list[index - 1].id)
    }

    /// Jumps the running fade to its end.
    func finishFade() {
        guard let fade = activeFade else { return }
        if let spatial = fade.apply(progress: 1, to: &storage.fixtures) { applySpatial(spatial) }
        activeFade = nil
        fadeProgress = 1
        structureRevision &+= 1
    }

    func updateCueProperties(_ id: UUID, name: String, fadeTime: Double) {
        guard let i = show.cues.firstIndex(where: { $0.id == id }) else { return }
        show.cues[i].name = name
        show.cues[i].fadeTime = max(0, fadeTime)
    }

    /// Makes the cue stop every phaser when fired (otherwise phasers track from the previous cue).
    func setCueStopsPhasers(_ id: UUID) {
        guard let i = show.cues.firstIndex(where: { $0.id == id }) else { return }
        show.cues[i].phasers = []
    }

    func deleteCue(_ id: UUID) {
        show.cues.removeAll { $0.id == id }
        if currentCueID == id { currentCueID = nil }
    }

    func moveCue(_ id: UUID, by offset: Int) {
        let list = cueList
        guard let i = list.firstIndex(where: { $0.id == id }), list.indices.contains(i + offset),
              let from = show.cues.firstIndex(where: { $0.id == id }),
              let to = show.cues.firstIndex(where: { $0.id == list[i + offset].id }) else { return }
        show.cues.swapAt(from, to)
    }

    // MARK: - Library

    func importLibrary() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = true
        panel.message = "Elige perfiles de Open Fixture Library (.json) o perfiles exportados por Foton"
        guard panel.runModal() == .OK else { return }
        var errors: [String] = []
        for url in panel.urls {
            do {
                for profile in try LibraryImporter.load(url: url) {
                    show.library.removeAll { $0.id == profile.id }
                    show.library.append(profile)
                }
            } catch {
                errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !errors.isEmpty { alert("Algunos archivos no se importaron", errors.joined(separator: "\n")) }
    }

    func exportProfile(_ profile: FixtureProfile) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(profile.manufacturer) \(profile.name).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try encoder.encode(profile).write(to: url) } catch { alert("No se pudo exportar", error.localizedDescription) }
    }

    // MARK: - Files

    func newShow() {
        show = Show()
        programmerStorage.clear()
        outputFixtures = []
        currentCueID = nil
        activeFade = nil
        selection = []
        fileURL = nil
        effectCenter = show.target
    }

    /// Truss of moving heads plus floor PARs, all ready to play with the spatial target.
    func loadDemo() {
        newShow()
        let wash = BuiltInLibrary.profiles.first { $0.name == "Cabeza móvil Wash RGBW" }!
        let spot = BuiltInLibrary.profiles.first { $0.name == "Cabeza móvil Spot" }!
        let par = BuiltInLibrary.profiles.first { $0.name == "PAR RGBW" }!
        addFixtures(profile: wash, modeIndex: 0, count: 4, universe: 1, startAddress: nil, namePrefix: "Wash", spacing: 2.5, height: 6)
        addFixtures(profile: spot, modeIndex: 0, count: 2, universe: 1, startAddress: nil, namePrefix: "Spot", spacing: 6, height: 6)
        addFixtures(profile: par, modeIndex: 1, count: 6, universe: 2, startAddress: nil, namePrefix: "PAR", spacing: 1.8, height: 0)
        let colors: [(Double, Double, Double)] = [(1, 0.2, 0.1), (0.1, 0.4, 1), (1, 0.2, 0.1), (0.1, 0.4, 1)]
        for i in show.fixtures.indices {
            if show.fixtures[i].profile.id == spot.id { show.fixtures[i].position.z = -2.5 }
            if show.fixtures[i].profile.id == par.id {
                show.fixtures[i].position.z = -3.8
                show.fixtures[i].rotation = Vec3(-20, 0, 180)
                show.fixtures[i].state[.blue] = 1
                show.fixtures[i].state[.red] = 0.6
                show.fixtures[i].state[.green] = 0
            }
            if show.fixtures[i].profile.id == wash.id {
                let c = colors[i % colors.count]
                show.fixtures[i].state[.red] = c.0
                show.fixtures[i].state[.green] = c.1
                show.fixtures[i].state[.blue] = c.2
            }
            show.fixtures[i].state[.intensity] = 0.9
            show.fixtures[i].followsTarget = show.fixtures[i].profile.isMovingHead
        }
        show.effect = .figureEight
        show.effectRadius = 3
        effectCenter = show.target

        let ids = { (profile: FixtureProfile) in self.show.fixtures.filter { $0.profile.id == profile.id }.map(\.id) }
        show.groups = [
            FixtureGroup(name: "Wash", fixtureIDs: ids(wash)),
            FixtureGroup(name: "Spots", fixtureIDs: ids(spot)),
            FixtureGroup(name: "PAR piso", fixtureIDs: ids(par)),
            FixtureGroup(name: "Cabezas", fixtureIDs: ids(wash) + ids(spot)),
        ]
        show.phasers = [
            Phaser(name: "Ola PAR", fixtureIDs: ids(par), attribute: .dimmer, speed: 0.6, running: false),
            Phaser(name: "Arcoíris Wash", fixtureIDs: ids(wash), attribute: .hue, running: false),
            Phaser(name: "Abanico tilt", fixtureIDs: ids(wash), attribute: .tilt, size: 20, wings: 2, running: false),
        ]
        recordCue()
        show.cues[0].phasers = []

        // Cue 2: cold circle, PARs dimmed.
        for i in show.fixtures.indices {
            if show.fixtures[i].profile.id == par.id { show.fixtures[i].state[.intensity] = 0.2 }
            if show.fixtures[i].profile.id == wash.id {
                show.fixtures[i].state[.red] = 0.3
                show.fixtures[i].state[.green] = 0.9
                show.fixtures[i].state[.blue] = 1
            }
        }
        applySpatial(SpatialSnapshot(center: Vec3(0, 0, 1), effect: .circle, radius: 2, speed: 0.15))
        show.phasers[0].running = true
        recordCue()

        // Cue 3: only spots on a fixed point center stage.
        for i in show.fixtures.indices {
            show.fixtures[i].state[.intensity] = show.fixtures[i].profile.id == spot.id ? 1 : 0
        }
        applySpatial(SpatialSnapshot(center: Vec3(0, 1.5, 0.5), effect: .none, radius: 2, speed: 0.15))
        recordCue()
        show.cues[2].fadeTime = 4
        show.cues[2].phasers = []
        fire(show.cues[0].id, fadeOverride: 0)
        selection = []
    }

    func openShow() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            show = try JSONDecoder().decode(Show.self, from: Data(contentsOf: url))
            programmerStorage.clear()
            outputFixtures = []
            currentCueID = nil
            activeFade = nil
            fileURL = url
            selection = []
            effectCenter = show.target
        } catch {
            alert("No se pudo abrir el show", error.localizedDescription)
        }
    }

    func saveShow(as: Bool = false) {
        var url = fileURL
        if url == nil || `as` {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "Show.foton.json"
            guard panel.runModal() == .OK else { return }
            url = panel.url
        }
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(show).write(to: url)
            fileURL = url
        } catch {
            alert("No se pudo guardar", error.localizedDescription)
        }
    }

    private func alert(_ title: String, _ message: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.runModal()
    }
}
