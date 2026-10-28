import AppKit
import FotonCore
import Observation
import UniformTypeIdentifiers

/// App state: the show, the selection, playbacks and the DMX output loop.
@MainActor @Observable
final class ShowController {
    /// The show lives in unobserved storage so the 40 Hz engine doesn't redraw the whole UI.
    /// Edits made through `show` bump `structureRevision` (everything that reads `show` updates);
    /// the engine writes `storage` directly and bumps `liveRevision` at `uiRate`, which only the
    /// views that animate (plan, faders, executors) observe.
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
    /// Selection in the order fixtures were picked; drives phaser spread, groups and cue spread.
    private(set) var selectionOrder: [UUID] = []

    /// Operator edits on top of playback, until Clear.
    @ObservationIgnored private var programmerStorage = Programmer()
    var programmer: Programmer {
        _ = structureRevision
        return programmerStorage
    }

    /// One playback per cue list (executor).
    @ObservationIgnored private var playbacks: [UUID: Playback] = [:]
    @ObservationIgnored private var nextPriority = 1
    /// Cue list that GO, Store and the cue bar act on.
    var selectedListID: UUID?
    /// Marker moved by the plan view and the spatial bar.
    var activeMarkerID: UUID = Marker.mainID

    @ObservationIgnored private var markerFade: (from: [UUID: SpatialSnapshot], to: [UUID: SpatialSnapshot],
                                                 start: Double, fade: Double, delay: Double)?
    @ObservationIgnored private(set) var markerPositions: [UUID: Vec3] = [:]
    @ObservationIgnored private var fadingLists = Set<UUID>()

    /// What goes out: playbacks → programmer → aiming → phasers. Recomputed every engine frame.
    @ObservationIgnored private(set) var outputFixtures: [Fixture] = []
    @ObservationIgnored private var mixedFixtures: [Fixture] = []
    @ObservationIgnored private var lastStructureRevision = 0
    /// Last camera of the 3D view, for "as seen from the viewer" ordering. Starts at the default camera.
    @ObservationIgnored var viewer = ViewerFrame.looking(from: SIMD3(0, 6, 16), at: SIMD3(0, 2, 0))

    /// `outputFixtures` for SwiftUI views that animate.
    var liveFixtures: [Fixture] {
        _ = liveRevision
        return outputFixtures
    }

    var liveMarkerPositions: [UUID: Vec3] {
        _ = liveRevision
        return markerPositions
    }

    var grandMaster = 1.0
    var blackout = false
    var defaultFadeTime = 2.0
    /// Last rendered frames, for the DMX monitor.
    private(set) var frames: [Int: [UInt8]] = [:]
    private(set) var outputError: String?
    var fileURL: URL?
    /// Result of the last command line entry.
    private(set) var commandFeedback: (text: String, isError: Bool)?
    private(set) var commandHistory: [String] = []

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

    private var now: Double { Date().timeIntervalSince(startTime) }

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

    private func select(_ ids: [UUID], add: Bool = false) {
        if add {
            let order = selectionOrder + ids.filter { !selection.contains($0) }
            selection.formUnion(ids)
            selectionOrder = order
        } else {
            selection = Set(ids)
            selectionOrder = ids
        }
    }

    // MARK: - Engine

    private func tick() {
        let time = now
        var moved = false

        if let mf = markerFade {
            let x = mf.fade > 0 ? min(max((time - mf.start - mf.delay) / mf.fade, 0), 1) : (time - mf.start >= mf.delay ? 1 : 0)
            let p = x * x * (3 - 2 * x)
            for (id, target) in mf.to {
                guard let i = storage.markers.firstIndex(where: { $0.id == id }), let from = mf.from[id] else { continue }
                storage.markers[i].spatial = from.interpolated(to: target, p)
            }
            moved = true
            if x >= 1 {
                markerFade = nil
                structureRevision &+= 1
            }
        }
        markerPositions = Dictionary(storage.markers.map { ($0.id, $0.spatial.position(time: time)) },
                                     uniquingKeysWith: { a, _ in a })
        if storage.markers.contains(where: { $0.spatial.effect != .none }) { moved = true }

        mixedFixtures = Mixer.mix(storage.fixtures, playbacks: Array(playbacks.values), time: time)
        let previous = Dictionary(outputFixtures.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        let composed = Composer.compose(base: mixedFixtures, programmer: programmerStorage, presets: storage.presetPool,
                                        phasers: storage.phasers, markers: markerPositions, time: time, previous: previous)
        moved = composed != outputFixtures || moved
        outputFixtures = composed
        let rendered = DMXRenderer.render(composed, grandMaster: grandMaster, blackout: blackout)

        // A list finishing its fade changes what the cue bar shows.
        let fading = Set(playbacks.values.filter { $0.isFading(at: time) }.map(\.listID))
        let fadeEnded = !fadingLists.subtracting(fading).isEmpty
        fadingLists = fading

        liveTicks &+= 1
        let uiFrame = liveTicks % max(Int(Self.frameRate / Self.uiRate), 1) == 0
        let edited = structureRevision != lastStructureRevision
        lastStructureRevision = structureRevision
        if fadeEnded {
            structureRevision &+= 1
        } else if (moved || !fading.isEmpty) && (uiFrame || edited) {
            liveRevision &+= 1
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

    // MARK: - Patch editing

    /// Applies `change` to every selected fixture (patch and placement).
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
        select(added)
    }

    func deleteSelected() {
        show.fixtures.removeAll { selection.contains($0.id) }
        selection = []
    }

    /// Moves fixtures to new universe/address pairs in one edit. Addresses are clamped so the footprint fits.
    func repatch(_ moves: [UUID: (universe: Int, address: Int)]) {
        for i in storage.fixtures.indices {
            guard let move = moves[storage.fixtures[i].id] else { continue }
            let footprint = storage.fixtures[i].footprint
            storage.fixtures[i].universe = max(1, move.universe)
            storage.fixtures[i].address = min(max(1, move.address), max(1, 513 - footprint))
        }
        structureRevision &+= 1
    }

    /// Places `ids` back to back in `universe`, starting at `address` (in the given order).
    func patchSequentially(_ ids: [UUID], universe: Int, from address: Int) {
        var next = address
        var moves: [UUID: (universe: Int, address: Int)] = [:]
        for id in ids {
            guard let f = storage.fixtures.first(where: { $0.id == id }) else { continue }
            moves[id] = (universe, next)
            next += f.footprint
        }
        repatch(moves)
    }

    /// Packs the selection (in selection order) into the first free block of `universe`.
    @discardableResult
    func autoPatchSelection(universe: Int) -> Bool {
        let ids = selectionOrder
        let footprint = selectedFixtures.reduce(0) { $0 + $1.footprint }
        var probe = storage
        probe.fixtures.removeAll { selection.contains($0.id) }
        guard let start = probe.nextFreeAddress(universe: universe, footprint: footprint) else { return false }
        patchSequentially(ids, universe: universe, from: start)
        return true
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
        select(copies)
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

    /// Playback + programmer for one fixture, with live pan/tilt while it follows a marker.
    func programmedFixture(_ id: UUID) -> Fixture? {
        _ = structureRevision
        guard let base = storage.fixtures.first(where: { $0.id == id }) else { return nil }
        let mixed = mixedFixtures.first { $0.id == id } ?? base
        var f = programmerStorage.applied(to: mixed, presets: storage.presetPool)
        if f.followsTarget, let live = outputFixtures.first(where: { $0.id == id }) {
            f.state.pan = live.state.pan
            f.state.tilt = live.state.tilt
        }
        return f
    }

    // MARK: - Color

    /// Visible color of the first selected fixture with color mixing (white emitter folded back into RGB).
    var selectionColor: RGB? {
        guard let f = selectedFixtures.first(where: { $0.mode.has(.red) || $0.mode.has(.cyan) }),
              let s = programmedFixture(f.id)?.state else { return nil }
        if f.mode.has(.red) {
            let w = f.mode.has(.white) ? s[.white] : 0
            return RGB(s[.red] + w, s[.green] + w, s[.blue] + w)
        }
        return RGB(1 - s[.cyan], 1 - s[.magenta], 1 - s[.yellow])
    }

    /// Sets the selection's color in the programmer. With `useWhite`, RGBW fixtures put the common part on white.
    func setSelectionColor(_ color: RGB, useWhite: Bool) {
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
            if f.mode.has(.cyan) { // subtractive mixing
                p.values[.cyan] = 1 - color.r
                p.values[.magenta] = 1 - color.g
                p.values[.yellow] = 1 - color.b
            }
        }
    }

    // MARK: - Spatial

    /// One-shot aim of the selection at `point` (stored in the programmer, stops following).
    func aimSelected(at point: Vec3) {
        program { p, f in
            guard let current = self.programmedFixture(f.id), let angles = Spatial.aim(current, at: point) else { return }
            p.pan = angles.pan
            p.tilt = angles.tilt
            p.follow = Follow.none
        }
    }

    /// Makes the selection follow a marker (the active one by default), in the programmer.
    func followSelected(_ markerID: UUID? = nil) {
        let id = markerID ?? activeMarkerID
        program { p, f in
            guard f.profile.isMovingHead else { return }
            p.pan = nil
            p.tilt = nil
            p.follow = .marker(id)
        }
    }

    func stopFollowingSelected() {
        program { p, f in
            guard f.profile.isMovingHead, let current = self.programmedFixture(f.id) else { return }
            p.pan = current.state.pan
            p.tilt = current.state.tilt
            p.follow = Follow.none
        }
    }

    var activeMarker: Marker? { show.markers.first { $0.id == activeMarkerID } }

    func updateMarker(_ id: UUID, _ change: (inout Marker) -> Void) {
        guard let i = show.markers.firstIndex(where: { $0.id == id }) else { return }
        change(&show.markers[i])
    }

    /// Moves a marker's center; followers update on the next frame.
    func setMarkerCenter(_ id: UUID, _ center: Vec3) {
        updateMarker(id) { $0.spatial.center = center }
    }

    func addMarker() {
        let n = show.markers.count + 1
        let marker = Marker(name: "Marcador \(n)", hue: Double(n) * 0.17, spatial: SpatialSnapshot(center: Vec3(0, 1.5, 0)))
        show.markers.append(marker)
        activeMarkerID = marker.id
    }

    func deleteMarker(_ id: UUID) {
        guard id != Marker.mainID else { return }
        show.markers.removeAll { $0.id == id }
        if activeMarkerID == id { activeMarkerID = Marker.mainID }
    }

    // MARK: - Ordering

    /// Reorders the current selection spatially (drives phaser spread, new groups and cue spread).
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

    @discardableResult
    func storeGroup(number: Int? = nil) -> String {
        guard !selectionOrder.isEmpty else { return "No hay selección" }
        if let number, show.groups.indices.contains(number - 1) {
            show.groups[number - 1].fixtureIDs = selectionOrder
            return "Grupo \(number) actualizado"
        }
        show.groups.append(FixtureGroup(name: "Grupo \(show.groups.count + 1)", fixtureIDs: selectionOrder))
        return "Grupo \(show.groups.count) guardado"
    }

    func selectGroup(_ id: UUID, additive: Bool) {
        guard let group = show.groups.first(where: { $0.id == id }) else { return }
        let existing = Set(storage.fixtures.map(\.id))
        select(group.fixtureIDs.filter(existing.contains), add: additive)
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

    // MARK: - Presets

    /// Puts a reference to the preset in the programmer for the selected fixtures it contains.
    @discardableResult
    func applyPreset(_ id: UUID) -> String {
        guard let preset = show.presets.first(where: { $0.id == id }) else { return "No existe ese preset" }
        var applied = 0
        program { p, f in
            guard preset.values[f.id] != nil else { return }
            p.remove(preset.feature, mode: f.mode)
            p.presets[preset.feature] = preset.id
            applied += 1
        }
        return applied > 0 ? "\(preset.name) en \(applied) luminarias" : "Ninguna luminaria seleccionada está en «\(preset.name)»"
    }

    /// Stores the selection's current look of `feature` as a preset (new, or updating `number`),
    /// and leaves a reference to it in the programmer.
    @discardableResult
    func storePreset(_ feature: FeatureGroup, number: Int? = nil) -> String {
        let fixtures = selectedFixtures.compactMap { programmedFixture($0.id) }
            .filter { f in f.mode.channels.contains { $0.kind.feature == feature } }
        guard !fixtures.isEmpty else { return "Selecciona luminarias con \(feature.rawValue.lowercased())" }
        let values = Dictionary(fixtures.map { ($0.id, FixtureValues.capture($0, feature: feature)) },
                                uniquingKeysWith: { a, _ in a })
        let pool = show.presets(for: feature)
        let id: UUID
        let message: String
        if let number, pool.indices.contains(number - 1) {
            id = pool[number - 1].id
            updatePreset(id) { $0.values.merge(values) { _, new in new } }
            message = "Preset \(feature.number).\(number) actualizado"
        } else {
            let preset = Preset(name: "\(feature.rawValue) \(pool.count + 1)", feature: feature, values: values)
            show.presets.append(preset)
            id = preset.id
            message = "Preset \(feature.number).\(pool.count + 1) guardado"
        }
        applyPreset(id)
        return message
    }

    func updatePreset(_ id: UUID, _ change: (inout Preset) -> Void) {
        guard let i = show.presets.firstIndex(where: { $0.id == id }) else { return }
        change(&show.presets[i])
    }

    func deletePreset(_ id: UUID) {
        show.presets.removeAll { $0.id == id }
    }

    // MARK: - Phasers

    /// New phaser on the current selection (in selection order).
    func addPhaser(_ attribute: PhaserAttribute) {
        let ids = selectedFixtures.filter { !attribute.needsMovingHead || $0.profile.isMovingHead }.map(\.id)
        guard !ids.isEmpty else { return }
        var phaser = Phaser(name: "\(attribute.rawValue) \(show.phasers.count + 1)", fixtureIDs: ids, attribute: attribute)
        if attribute == .targetCircle { phaser.marker = activeMarkerID }
        show.phasers.append(phaser)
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

    // MARK: - Cue lists and playback

    var selectedList: CueList? {
        let lists = show.cueLists
        return lists.first { $0.id == selectedListID } ?? lists.first
    }

    func list(_ id: UUID?) -> CueList? {
        guard let id else { return selectedList }
        return show.cueLists.first { $0.id == id }
    }

    /// Cue list by 1-based executor number (selected list if nil).
    func listID(number: Int?) -> UUID? {
        guard let number else { return selectedList?.id }
        let lists = show.cueLists
        return lists.indices.contains(number - 1) ? lists[number - 1].id : nil
    }

    func cueIndex(of listID: UUID) -> Int? {
        _ = structureRevision
        return playbacks[listID]?.cueIndex
    }

    func level(of listID: UUID) -> Double {
        _ = structureRevision
        return playbacks[listID]?.level ?? 1
    }

    func setLevel(of listID: UUID, _ value: Double) {
        playbacks[listID, default: Playback(listID: listID)].level = min(max(value, 0), 1)
        structureRevision &+= 1
    }

    func progress(of listID: UUID) -> Double {
        _ = liveRevision
        return playbacks[listID]?.progress(at: now) ?? 1
    }

    /// Starts cue `index` of a list.
    func fire(list listID: UUID, index: Int, fadeOverride: Double? = nil) {
        guard let list = storage.cueLists.first(where: { $0.id == listID }), list.cues.indices.contains(index) else { return }
        var cue = list.cues[index]
        if let fadeOverride {
            cue.fade = fadeOverride
            cue.delay = 0
            cue.spread = 0
            cue.featureTiming = [:]
        }
        let modes = storage.modes
        let pool = storage.presetPool
        let target = list.tracked(upTo: index, modes: modes).reduce(into: [UUID: FixtureValues]()) { result, entry in
            guard let mode = modes[entry.key] else { return }
            result[entry.key] = entry.value.resolved(fixtureID: entry.key, mode: mode, presets: pool)
        }
        let visible = Dictionary(outputFixtures.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        let time = now
        nextPriority += 1
        playbacks[listID, default: Playback(listID: listID)]
            .go(to: index, cue: cue, target: target, visible: visible, modes: modes, time: time, priority: nextPriority)

        let markers = list.trackedMarkers(upTo: index)
        if !markers.isEmpty {
            let current = Dictionary(storage.markers.map { ($0.id, $0.spatial) }, uniquingKeysWith: { a, _ in a })
            let timing = cue.timing(for: .position)
            markerFade = (current, markers, time, timing.fade, timing.delay)
        }
        if let running = list.trackedPhasers(upTo: index).map(Set.init) {
            for i in storage.phasers.indices { storage.phasers[i].running = running.contains(storage.phasers[i].id) }
        }
        selectedListID = listID
        structureRevision &+= 1
        tick()
    }

    func go(list id: UUID? = nil) {
        guard let list = list(id), !list.cues.isEmpty else { return }
        let next = playbacks[list.id]?.cueIndex.map { ($0 + 1) % list.cues.count } ?? 0
        fire(list: list.id, index: next)
    }

    func back(list id: UUID? = nil) {
        guard let list = list(id), let index = playbacks[list.id]?.cueIndex, index > 0 else { return }
        fire(list: list.id, index: index - 1)
    }

    func off(list id: UUID? = nil) {
        guard let list = list(id) else { return }
        playbacks[list.id]?.release()
        structureRevision &+= 1
    }

    /// Jumps the selected list's running fade to its end.
    func finishFade() {
        guard let list = selectedList, let index = playbacks[list.id]?.cueIndex else { return }
        fire(list: list.id, index: index, fadeOverride: 0)
        markerFade = nil
    }

    /// Stores the programmer as a cue (tracking: only what's in the programmer), then plays it and clears.
    @discardableResult
    func storeCue(number: Int? = nil, list id: UUID? = nil) -> String {
        guard let listID = id ?? selectedList?.id,
              let li = storage.cueLists.firstIndex(where: { $0.id == listID }) else { return "No hay lista de cues" }
        let list = storage.cueLists[li]
        let current = playbacks[listID]?.cueIndex
        let index: Int
        let isUpdate: Bool
        if let number, list.cues.indices.contains(number - 1) {
            index = number - 1
            isUpdate = true
        } else {
            index = number.map { min($0 - 1, list.cues.count) } ?? (current.map { $0 + 1 } ?? list.cues.count)
            isUpdate = false
        }

        let modes = storage.modes
        let programmed = Set(programmerStorage.entries.keys)
        let order = selectionOrder.filter(programmed.contains)
            + storage.fixtures.map(\.id).filter { programmed.contains($0) && !selectionOrder.contains($0) }

        // Markers and phasers are stored only when they differ from what the list already tracks.
        let before = index - 1
        let trackedMarkers = before >= 0 ? list.trackedMarkers(upTo: before) : [:]
        let markerChanges = Dictionary(storage.markers.compactMap { m in
            trackedMarkers[m.id] == m.spatial ? nil : (m.id, m.spatial)
        }, uniquingKeysWith: { a, _ in a })
        let running = storage.phasers.filter(\.running).map(\.id)
        let trackedPhasers = before >= 0 ? list.trackedPhasers(upTo: before) ?? [] : []
        let phaserChange: [UUID]? = Set(running) == Set(trackedPhasers) ? nil : running

        guard !programmerStorage.isEmpty || !markerChanges.isEmpty || phaserChange != nil || isUpdate else {
            return "El programmer está vacío: cambia algo antes de grabar"
        }

        var lists = storage.cueLists
        if isUpdate {
            var cue = lists[li].cues[index]
            for (fid, values) in programmerStorage.entries {
                guard let mode = modes[fid] else { continue }
                cue.values[fid, default: FixtureValues()].merge(values, mode: mode)
            }
            cue.order += order.filter { !cue.order.contains($0) }
            cue.markers.merge(markerChanges) { _, new in new }
            if let phaserChange { cue.phasers = phaserChange }
            lists[li].cues[index] = cue
        } else {
            let cue = Cue(name: "Cue \(list.cues.count + 1)", fade: defaultFadeTime, values: programmerStorage.entries,
                          order: order, markers: markerChanges, phasers: phaserChange)
            lists[li].cues.insert(cue, at: index)
        }
        show.cueLists = lists
        programmerStorage.clear()
        fire(list: listID, index: index, fadeOverride: 0)
        return isUpdate ? "Cue \(index + 1) actualizada en \(list.name)" : "Cue \(index + 1) grabada en \(list.name)"
    }

    func updateCue(list listID: UUID, cue cueID: UUID, _ change: (inout Cue) -> Void) {
        guard let li = show.cueLists.firstIndex(where: { $0.id == listID }),
              let ci = show.cueLists[li].cues.firstIndex(where: { $0.id == cueID }) else { return }
        change(&show.cueLists[li].cues[ci])
    }

    /// Merges the programmer into an existing cue.
    func mergeProgrammer(into cueID: UUID, list listID: UUID) {
        guard let index = show.cueLists.first(where: { $0.id == listID })?.cues.firstIndex(where: { $0.id == cueID }) else { return }
        storeCue(number: index + 1, list: listID)
    }

    func deleteCue(list listID: UUID, cue cueID: UUID) {
        guard let li = show.cueLists.firstIndex(where: { $0.id == listID }),
              let ci = show.cueLists[li].cues.firstIndex(where: { $0.id == cueID }) else { return }
        show.cueLists[li].cues.remove(at: ci)
        if let current = playbacks[listID]?.cueIndex, current >= show.cueLists[li].cues.count {
            playbacks[listID]?.release()
        }
    }

    func moveCue(list listID: UUID, cue cueID: UUID, by offset: Int) {
        guard let li = show.cueLists.firstIndex(where: { $0.id == listID }),
              let ci = show.cueLists[li].cues.firstIndex(where: { $0.id == cueID }),
              show.cueLists[li].cues.indices.contains(ci + offset) else { return }
        show.cueLists[li].cues.swapAt(ci, ci + offset)
    }

    func addList() {
        let list = CueList(name: "Lista \(show.cueLists.count + 1)")
        show.cueLists.append(list)
        selectedListID = list.id
    }

    func renameList(_ id: UUID, to name: String) {
        guard let i = show.cueLists.firstIndex(where: { $0.id == id }) else { return }
        show.cueLists[i].name = name
    }

    func deleteList(_ id: UUID) {
        guard show.cueLists.count > 1 else { return }
        playbacks[id] = nil
        show.cueLists.removeAll { $0.id == id }
        if selectedListID == id { selectedListID = show.cueLists.first?.id }
    }

    // MARK: - Command line

    func runCommand(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        commandHistory.append(trimmed)
        do {
            var messages: [String] = []
            for command in try CommandParser.parse(trimmed) {
                if let message = try execute(command) { messages.append(message) }
            }
            commandFeedback = (messages.isEmpty ? "OK" : messages.joined(separator: " · "), false)
        } catch {
            commandFeedback = (error.localizedDescription, true)
        }
    }

    private func execute(_ command: Command) throws -> String? {
        func fail(_ message: String) -> CommandError { CommandError(message: message) }
        let fixtures = storage.fixtures
        switch command {
        case .select(let numbers, let add):
            let missing = numbers.filter { !fixtures.indices.contains($0 - 1) }
            guard missing.isEmpty else { throw fail("No existe la luminaria \(missing[0]) (hay \(fixtures.count))") }
            select(numbers.map { fixtures[$0 - 1].id }, add: add)
            return nil
        case .selectGroup(let n):
            let groups = storage.groups
            guard groups.indices.contains(n - 1) else { throw fail("No existe el grupo \(n)") }
            selectGroup(groups[n - 1].id, additive: false)
            return nil
        case .at(let value, let relative):
            guard !selection.isEmpty else { throw fail("No hay selección") }
            program { p, f in
                let current = self.programmedFixture(f.id)?.state[.intensity] ?? 0
                p.values[.intensity] = min(max(relative ? current + value : value, 0), 1)
            }
            return nil
        case .applyPreset(let feature, let number):
            guard let group = FeatureGroup(number: feature) else { throw fail("Tipo de preset inválido") }
            let pool = storage.presets(for: group)
            guard pool.indices.contains(number - 1) else { throw fail("No existe el preset \(feature).\(number)") }
            return applyPreset(pool[number - 1].id)
        case .storeCue(let number, let list):
            guard let id = listID(number: list) else { throw fail("No existe la lista \(list ?? 0)") }
            return storeCue(number: number, list: id)
        case .storePreset(let feature, let number):
            guard let group = FeatureGroup(number: feature) else { throw fail("Tipo de preset inválido") }
            return storePreset(group, number: number)
        case .storeGroup(let number):
            return storeGroup(number: number)
        case .go(let list):
            guard let id = listID(number: list) else { throw fail("No existe la lista \(list ?? 0)") }
            go(list: id)
            return nil
        case .back(let list):
            guard let id = listID(number: list) else { throw fail("No existe la lista \(list ?? 0)") }
            back(list: id)
            return nil
        case .goto(let cue, let list):
            guard let id = listID(number: list), let l = self.list(id) else { throw fail("No existe la lista \(list ?? 0)") }
            guard l.cues.indices.contains(cue - 1) else { throw fail("La lista \(l.name) no tiene cue \(cue)") }
            fire(list: id, index: cue - 1)
            return nil
        case .off(let list):
            guard let id = listID(number: list) else { throw fail("No existe la lista \(list ?? 0)") }
            off(list: id)
            return nil
        case .clear:
            clearProgrammer()
            return "Programmer limpio"
        case .follow(let marker):
            guard !selection.isEmpty else { throw fail("No hay selección") }
            if marker == 0 {
                stopFollowingSelected()
                return nil
            }
            let markers = storage.markers
            guard markers.indices.contains(marker - 1) else { throw fail("No existe el marcador \(marker)") }
            followSelected(markers[marker - 1].id)
            return "Siguen a \(markers[marker - 1].name)"
        case .deleteCue(let cue, let list):
            guard let id = listID(number: list), let l = self.list(id), l.cues.indices.contains(cue - 1) else {
                throw fail("No existe esa cue")
            }
            deleteCue(list: id, cue: l.cues[cue - 1].id)
            return "Cue \(cue) borrada"
        case .deletePreset(let feature, let number):
            guard let group = FeatureGroup(number: feature) else { throw fail("Tipo de preset inválido") }
            let pool = storage.presets(for: group)
            guard pool.indices.contains(number - 1) else { throw fail("No existe el preset \(feature).\(number)") }
            deletePreset(pool[number - 1].id)
            return "Preset \(feature).\(number) borrado"
        case .deleteGroup(let n):
            guard storage.groups.indices.contains(n - 1) else { throw fail("No existe el grupo \(n)") }
            deleteGroup(storage.groups[n - 1].id)
            return "Grupo \(n) borrado"
        }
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

    private func resetRuntime() {
        programmerStorage.clear()
        playbacks = [:]
        markerFade = nil
        outputFixtures = []
        mixedFixtures = []
        selection = []
        selectedListID = storage.cueLists.first?.id
        activeMarkerID = Marker.mainID
        commandFeedback = nil
    }

    func newShow() {
        show = Show()
        fileURL = nil
        resetRuntime()
    }

    func openShow() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            show = try JSONDecoder().decode(Show.self, from: Data(contentsOf: url))
            fileURL = url
            resetRuntime()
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
