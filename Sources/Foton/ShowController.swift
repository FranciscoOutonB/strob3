import AppKit
import FotonCore
import Observation
import UniformTypeIdentifiers

/// App state: the show, the selection and the DMX output loop.
@MainActor @Observable
final class ShowController {
    var show = Show()
    var selection: Set<UUID> = []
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

    var selectedFixtures: [Fixture] { show.fixtures.filter { selection.contains($0.id) } }

    // MARK: - Engine

    private func tick() {
        if let fade = activeFade {
            let t = fade.progress(elapsed: Date().timeIntervalSince(fadeStart))
            if let spatial = fade.apply(progress: t, to: &show.fixtures) { applySpatial(spatial) }
            fadeProgress = t
            if t >= 1 { activeFade = nil }
        }
        if show.effect != .none {
            let offset = show.effect.offset(time: Date().timeIntervalSince(startTime), radius: show.effectRadius, speed: show.effectSpeed)
            show.target = Vec3(effectCenter.simd + offset)
        }
        for i in show.fixtures.indices where show.fixtures[i].followsTarget {
            aim(index: i, at: show.target)
        }
        let rendered = DMXRenderer.render(show.fixtures, grandMaster: grandMaster, blackout: blackout)
        frames = rendered
        let settings = show.output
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
        for i in show.fixtures.indices where selection.contains(show.fixtures[i].id) {
            change(&show.fixtures[i])
        }
    }

    func update(_ id: UUID, _ change: (inout Fixture) -> Void) {
        guard let i = show.fixtures.firstIndex(where: { $0.id == id }) else { return }
        change(&show.fixtures[i])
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

    func aim(index i: Int, at target: Vec3) {
        if let angles = Spatial.aim(show.fixtures[i], at: target) {
            show.fixtures[i].state.pan = angles.pan
            show.fixtures[i].state.tilt = angles.tilt
        }
    }

    func aimSelected(at target: Vec3) {
        for i in show.fixtures.indices where selection.contains(show.fixtures[i].id) {
            aim(index: i, at: target)
        }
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

    private func applySpatial(_ s: SpatialSnapshot) {
        effectCenter = s.center
        show.effect = s.effect
        show.effectRadius = s.radius
        show.effectSpeed = s.speed
        if s.effect == .none { show.target = s.center }
    }

    /// Records every fixture plus the spatial target as a new cue after the current one.
    func recordCue() {
        let cue = Cue.record(name: "Cue \(cueList.count + 1)", fadeTime: defaultFadeTime,
                             fixtures: show.fixtures, spatial: currentSpatial)
        let insertAt = currentCueID.flatMap { id in show.cues.firstIndex { $0.id == id } }.map { $0 + 1 } ?? show.cues.count
        show.cues.insert(cue, at: insertAt)
        currentCueID = cue.id
    }

    /// Records only the selected fixtures as a preset (no spatial data).
    func recordPreset() {
        guard !selection.isEmpty else { return }
        let cue = Cue.record(name: "Preset \(presets.count + 1)", fadeTime: defaultFadeTime,
                             fixtures: show.fixtures, only: selection, spatial: nil)
        show.cues.append(cue)
    }

    /// Re-records a cue with the current look, keeping its name, fade and fixture set.
    func updateCue(_ id: UUID) {
        guard let i = show.cues.firstIndex(where: { $0.id == id }) else { return }
        let old = show.cues[i]
        var cue = Cue.record(name: old.name, fadeTime: old.fadeTime, fixtures: show.fixtures,
                             only: old.isPreset ? Set(old.entries.map(\.fixtureID)) : nil,
                             spatial: old.isPreset ? nil : currentSpatial)
        cue.id = old.id
        show.cues[i] = cue
    }

    func fire(_ id: UUID, fadeOverride: Double? = nil) {
        guard var cue = show.cues.first(where: { $0.id == id }) else { return }
        if let fadeOverride { cue.fadeTime = fadeOverride }
        activeFade = CueFade(cue: cue, fixtures: show.fixtures, spatial: currentSpatial)
        fadeStart = Date()
        fadeProgress = 0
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
        if let spatial = fade.apply(progress: 1, to: &show.fixtures) { applySpatial(spatial) }
        activeFade = nil
        fadeProgress = 1
    }

    func updateCueProperties(_ id: UUID, name: String, fadeTime: Double) {
        guard let i = show.cues.firstIndex(where: { $0.id == id }) else { return }
        show.cues[i].name = name
        show.cues[i].fadeTime = max(0, fadeTime)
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
        recordCue()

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
        recordCue()

        // Cue 3: only spots on a fixed point center stage.
        for i in show.fixtures.indices {
            show.fixtures[i].state[.intensity] = show.fixtures[i].profile.id == spot.id ? 1 : 0
        }
        applySpatial(SpatialSnapshot(center: Vec3(0, 1.5, 0.5), effect: .none, radius: 2, speed: 0.15))
        recordCue()
        show.cues[2].fadeTime = 4
        fire(show.cues[0].id, fadeOverride: 0)
        selection = []
    }

    func openShow() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            show = try JSONDecoder().decode(Show.self, from: Data(contentsOf: url))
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
