import Foundation

/// Absolute endpoints let the render thread keep moving without a UI tick.
public struct MarkerFade: Sendable {
    let from: [UUID: SpatialSnapshot]
    var to: [UUID: SpatialSnapshot]
    let start: Double
    let fade: Double
    let delay: Double

    func progress(at time: Double) -> Double {
        let elapsed = time - start - delay
        let x = fade > 0 ? min(max(elapsed / fade, 0), 1) : (elapsed >= 0 ? 1.0 : 0.0)
        return x * x * (3 - 2 * x)
    }

    func spatial(for marker: Marker, progress: Double) -> SpatialSnapshot {
        guard let a = from[marker.id], let b = to[marker.id] else { return marker.spatial }
        return a.interpolated(to: b, progress)
    }
}

/// Runtime state owned by one host. Only immutable snapshots cross to LightEngine.
public struct PlaybackEngine {
    private var playbacks: [UUID: Playback] = [:]
    public private(set) var markerFade: MarkerFade?
    private var nextPriority = 1
    private var state = PlaybackState()

    public func liveShow(_ document: Show) -> Show { state.applying(to: document) }

    public mutating func commit(_ edited: Show, to document: inout Show) {
        state.commit(edited, to: &document, fade: &markerFade)
    }

    public mutating func followTempo(_ bpm: Double?) {
        state.tempo = bpm
    }

    public mutating func restore(from old: Show, to new: Show) {
        state.restore(from: old, to: new, fade: &markerFade)
        let ids = Set(new.cueLists.map(\.id))
        playbacks = playbacks.filter { ids.contains($0.key) }
        for list in new.cueLists { reconcile(list: list) }
    }

    public init() {}

    public func cueIndex(of id: UUID) -> Int? { playbacks[id]?.cueIndex }
    public func level(of id: UUID) -> Double { playbacks[id]?.level ?? 1 }
    public func progress(of id: UUID, at time: Double) -> Double { playbacks[id]?.progress(at: time) ?? 1 }

    public func fadingLists(at time: Double) -> Set<UUID> {
        Set(playbacks.values.filter { $0.isFading(at: time) }.map(\.listID))
    }

    public mutating func setLevel(of id: UUID, _ value: Double) {
        playbacks[id, default: Playback(listID: id)].level = min(max(value, 0), 1)
    }

    public mutating func relabel(list id: UUID, index: Int, cue: Cue) {
        playbacks[id]?.relabel(index: index, cue: cue)
    }

    public mutating func reconcile(list: CueList) {
        if let index = cueIndex(of: list.id), !list.cues.indices.contains(index) {
            playbacks[list.id]?.release()
        }
    }

    public mutating func removeList(_ id: UUID) { playbacks[id] = nil }

    public enum Command {
        case go, back, off
        case fire(index: Int, fadeOverride: Double?)
    }

    @discardableResult
    public mutating func perform(_ command: Command, list: CueList, show document: Show,
                                 output: [Fixture], time: Double) -> Bool {
        let show = liveShow(document)
        let id = list.id
        let current = playbacks[id]?.cueIndex
        let index: Int
        var override: Double?
        switch command {
        case .off:
            playbacks[id]?.release()
            let phasers = list.phaserStatesAfterOff(show.phasers)
            if phasers != show.phasers { state.phasers = phasers }
            return true
        case .go:
            guard !list.cues.isEmpty else { return false }
            index = current.map { ($0 + 1) % list.cues.count } ?? 0
        case .back:
            guard let current, current > 0 else { return false }
            index = current - 1
        case .fire(let requested, let fade):
            index = requested
            override = fade
        }
        guard list.cues.indices.contains(index) else { return false }
        var cue = list.cues[index]
        if let override {
            cue.fade = override
            cue.delay = 0
            cue.spread = 0
            cue.featureTiming = [:]
        }
        let target = LiveMix.target(of: list, upTo: index, show: show)
        let visible = Dictionary(output.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        nextPriority += 1
        playbacks[id, default: Playback(listID: id)]
            .go(to: index, cue: cue, target: target, visible: visible, modes: show.modes,
                time: time, priority: nextPriority)
        let targets = list.trackedMarkers(upTo: index)
        if !targets.isEmpty {
            state.markers = show.markers
            let from = Dictionary(show.markers.map { ($0.id, $0.spatial) }, uniquingKeysWith: { a, _ in a })
            let timing = cue.timing(for: .position)
            markerFade = MarkerFade(from: from, to: targets, start: time, fade: timing.fade, delay: timing.delay)
        }
        let phasers = list.phaserStates(upTo: index, show.phasers)
        if phasers != show.phasers { state.phasers = phasers }
        return true
    }

    /// Resolve the same show and live overrides on every host.
    public func snapshot(show document: Show, time: Double, clock: EffectClock, speedMaster: Double,
                         programmer: Programmer, held: HeldControls, highlight: Set<UUID>,
                         effects: LiveFX, audio: AudioReactor.Output?, grandMaster: Double,
                         blackout: Bool, output: OutputSettings) -> EngineInput {
        let show = liveShow(document)
        let mixing = LiveMix.playbacks(Array(playbacks.values), audio: audio, flashing: held.flashing, swapping: held.swapping)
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
        input.markerFade = markerFade
        input.audio = audio
        input.highlight = highlight
        input.flashValues = LiveMix.flashValues(held.presets, pool: pool)
        input.liveFX = effects
        input.grandMaster = grandMaster * (audio?.master ?? 1)
        input.blackout = blackout
        input.output = output
        return input
    }

    public mutating func cancelMarkerFade() { markerFade = nil }

    /// Mirror the render position for the UI and the next cue, without editing the document.
    public mutating func advanceMarkers(time: Double) {
        guard let fade = markerFade, var markers = state.markers else { return }
        let p = fade.progress(at: time)
        for i in markers.indices where fade.to[markers[i].id] != nil {
            markers[i].spatial = fade.spatial(for: markers[i], progress: p)
        }
        state.markers = markers
        if p >= 1 { markerFade = nil }
    }
}

/// Momentary controls are observed by SwiftUI separately from the render loop.
public struct HeldControls {
    public private(set) var flashing: Set<UUID> = []
    public private(set) var swapping: UUID?
    public private(set) var presets: Set<UUID> = []
    private var started: Set<UUID> = []

    public init() {}

    /// Release only executors that this press started.
    public mutating func press(_ id: UUID, on: Bool, swap: Bool, startIfOff: Bool) -> PlaybackEngine.Command? {
        if swap {
            if on { swapping = id }
            else if swapping == id { swapping = nil }
        }
        if on {
            guard flashing.insert(id).inserted, startIfOff else { return nil }
            started.insert(id)
            return .fire(index: 0, fadeOverride: 0)
        }
        flashing.remove(id)
        return started.remove(id) == nil ? nil : .off
    }

    public mutating func setPreset(_ id: UUID, on: Bool) {
        if on { presets.insert(id) } else { presets.remove(id) }
    }
}
