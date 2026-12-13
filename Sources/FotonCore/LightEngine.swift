import Foundation
import os

/// Everything the engine needs to compute a frame, as the main thread last saw it.
/// The clock is given at `refTime` with its rates, so the engine can keep time moving on its own.
/// Shared by Foton (Mac) and the iPad show runner, so both render exactly the same.
public struct EngineInput: Sendable {
    public var refTime = 0.0
    public var seconds = 0.0
    public var beats = 0.0
    /// Effect seconds and beats per wall-clock second (speed master and BPM).
    public var secondsRate = 1.0
    public var beatsRate = 2.0

    public var fixtures: [Fixture] = []
    public var playbacks: [Playback] = []
    public var programmer = Programmer()
    public var presets: [UUID: Preset] = [:]
    public var phasers: [Phaser] = []
    public var follows: [FollowEffect] = []
    public var patterns: [PixelEffect] = []
    public var markers: [Marker] = []
    public var audio: AudioReactor.Output?
    public var highlight: Set<UUID> = []
    /// Presets held by their Flash buttons, already resolved to values per fixture.
    public var flashValues: [(UUID, FixtureValues)] = []
    public var liveFX = LiveFX()
    public var grandMaster = 1.0
    public var blackout = false
    public var output = OutputSettings()

    public init() {}
}

/// What the engine computed last, for the views.
public struct EngineOutput: Sendable {
    public var mixed: [Fixture] = []
    public var composed: [Fixture] = []
    public var frames: [Int: [UInt8]] = [:]
    public var serial = 0

    public init(mixed: [Fixture] = [], composed: [Fixture] = [], frames: [Int: [UInt8]] = [:], serial: Int = 0) {
        self.mixed = mixed
        self.composed = composed
        self.frames = frames
        self.serial = serial
    }
}

/// Computes the light output on its own high-priority thread at a fixed rate, so a busy UI (a heavy
/// redraw, a drag, a modal dialog) never stalls it. The main thread only publishes an `EngineInput` when
/// things change; between publishes the engine keeps fades, phasers, effects and chases running from the clock.
public final class LightEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "foton.engine", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var lock = os_unfair_lock()
    private var input = EngineInput()
    private var hasInput = false
    private var result = EngineOutput()
    /// Last output states, for the effects that ease from where they were (engine thread only).
    private var previous: [UUID: FixtureState] = [:]
    private let pump: OutputPump
    private let startTime: Date

    public init(pump: OutputPump, startTime: Date) {
        self.pump = pump
        self.startTime = startTime
    }

    public func start(rate: Double) {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: 1 / rate, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.step() }
        t.resume()
        timer = t
    }

    /// Main thread: the state to render from now on.
    public func publish(_ newInput: EngineInput) {
        os_unfair_lock_lock(&lock)
        input = newInput
        hasInput = true
        os_unfair_lock_unlock(&lock)
    }

    /// Main thread: the latest frame computed.
    public var latest: EngineOutput {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return result
    }

    /// Computes one frame now (also used by tests and right after loading a show).
    public func step() {
        os_unfair_lock_lock(&lock)
        let input = input, ready = hasInput
        os_unfair_lock_unlock(&lock)
        guard ready else { return }

        let time = Date().timeIntervalSince(startTime)
        // Never extrapolate far: if the main thread is gone for long, effects hold rather than race.
        let dt = min(max(time - input.refTime, 0), 2)
        let frame = Self.compute(input, time: time, seconds: input.seconds + dt * input.secondsRate,
                                 beats: input.beats + dt * input.beatsRate, previous: previous)
        previous = Dictionary(frame.composed.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        pump.publish(frame.frames, settings: input.output)

        os_unfair_lock_lock(&lock)
        result = EngineOutput(mixed: frame.mixed, composed: frame.composed, frames: frame.frames, serial: result.serial &+ 1)
        os_unfair_lock_unlock(&lock)
    }

    /// Playbacks → programmer → aiming → phasers → audio → highlight → held presets and live FX → links → DMX.
    public static func compute(_ input: EngineInput, time: Double, seconds: Double, beats: Double,
                               previous: [UUID: FixtureState]) -> (mixed: [Fixture], composed: [Fixture], frames: [Int: [UInt8]]) {
        let mixed = Mixer.mix(input.fixtures, playbacks: input.playbacks, time: time)
        let markers = Dictionary(input.markers.map { ($0.id, $0.spatial.position(time: seconds)) },
                                 uniquingKeysWith: { a, _ in a })
        var composed = Composer.compose(base: mixed, programmer: input.programmer, presets: input.presets,
                                        phasers: input.phasers, follows: input.follows, patterns: input.patterns,
                                        markers: markers, time: seconds, beats: beats, previous: previous)
        if let audio = input.audio { audio.applyDimmers(to: &composed) }
        if !input.highlight.isEmpty {
            for i in composed.indices where input.highlight.contains(composed[i].id) {
                composed[i].state = LiveLook.openWhite(composed[i], from: composed[i].state)
            }
        }
        if !input.flashValues.isEmpty {
            let index = Dictionary(composed.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            for (fixtureID, values) in input.flashValues {
                guard let i = index[fixtureID] else { continue }
                composed[i].state = values.applied(to: composed[i].state)
            }
        }
        if input.liveFX.isActive {
            input.liveFX.apply(to: &composed, beats: beats) { LiveLook.openWhite($0, from: $0.state) }
        }
        FixtureLinks.apply(&composed)
        let frames = DMXRenderer.render(composed, grandMaster: input.grandMaster, blackout: input.blackout)
        return (mixed, composed, frames)
    }
}

/// Sends DMX from its own high-priority thread at a fixed rate, whatever the UI is doing.
/// The engine only publishes its latest frame; the pump never waits for one. If the engine is late
/// (a heavy redraw, a modal dialog), the last frame is sent again, so the output never stops.
public final class OutputPump: @unchecked Sendable {
    private let output = DMXOutput()
    private let queue = DispatchQueue(label: "foton.dmx-output", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var lock = os_unfair_lock()
    private var frames: [Int: [UInt8]] = [:]
    private var settings = OutputSettings()
    private var errorText: String?
    private var sent = 0

    public var onError: (@Sendable (String?) -> Void)?

    public init() {}

    public func start(rate: Double) {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: 1 / rate, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.pump() }
        t.resume()
        timer = t
    }

    /// Called by the engine each frame; cheap and never blocks on the network.
    public func publish(_ frames: [Int: [UInt8]], settings: OutputSettings) {
        os_unfair_lock_lock(&lock)
        self.frames = frames
        self.settings = settings
        os_unfair_lock_unlock(&lock)
    }

    /// Frames sent so far (for an activity light).
    public var framesSent: Int {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return sent
    }

    private func pump() {
        os_unfair_lock_lock(&lock)
        let frames = frames, settings = settings
        os_unfair_lock_unlock(&lock)
        output.send(frames: frames, settings: settings)
        os_unfair_lock_lock(&lock)
        sent &+= 1
        os_unfair_lock_unlock(&lock)
        if output.lastError != errorText {
            errorText = output.lastError
            onError?(errorText)
        }
    }
}

/// Looks applied on top of the show: "find this fixture" and audio dimmers.
public enum LiveLook {
    /// Full, white, shutter open, no gobo/color wheel/prism: the "find this fixture" look.
    public static func openWhite(_ f: Fixture, from state: FixtureState) -> FixtureState {
        var s = state
        s[.intensity] = 1
        for kind in [ChannelKind.red, .green, .blue, .white] where f.mode.has(kind) { s[kind] = 1 }
        for kind in [ChannelKind.cyan, .magenta, .yellow, .amber, .uv, .lime] where f.mode.has(kind) { s[kind] = 0 }
        for channel in f.mode.channels where channel.fineLevel == 0 {
            switch channel.kind {
            case .shutter: s.raw[channel.name] = openShutterValue(channel)
            case .gobo, .colorWheel, .prism: s.raw[channel.name] = channel.ranges.first?.start ?? 0
            default: break
            }
        }
        return s
    }

    /// The start of a range labelled open, otherwise the channel default.
    public static func openShutterValue(_ channel: ChannelDefinition) -> Int {
        if let open = channel.ranges.first(where: { $0.label.lowercased().contains("abierto") || $0.label.lowercased() == "open" }) {
            return open.start
        }
        return channel.defaultValue
    }
}

extension AudioReactor.Output {
    /// Dimmer multipliers from audio links, on whole fixtures or single cells.
    public func applyDimmers(to fixtures: inout [Fixture]) {
        guard !fixtureDimmer.isEmpty || !cellDimmer.isEmpty else { return }
        for i in fixtures.indices {
            let id = fixtures[i].id
            if let m = fixtureDimmer[id] { fixtures[i].state[.intensity] *= m }
            if let cells = cellDimmer[id] {
                let mode = fixtures[i].mode
                let hasMaster = zip(mode.channels, mode.cells).contains { $0.kind == .intensity && $1 == nil }
                for (n, m) in cells {
                    var cell = fixtures[i].state.cells[n] ?? CellValues()
                    let base = cell.values[.intensity] ?? (hasMaster ? 1 : fixtures[i].state[.intensity])
                    cell.values[.intensity] = min(max(base * m, 0), 1)
                    fixtures[i].state.cells[n] = cell
                }
            }
        }
    }
}

/// Live mixing shared by Foton and the iPad runner: what audio, Flash and Swap do to executor levels and
/// phasers before the engine renders, and the tracked look a cue list plays at a given cue.
public enum LiveMix {
    /// Executor levels after audio links, Flash (full) and Swap (only the soloed one).
    public static func playbacks(_ playbacks: [Playback], audio: AudioReactor.Output?, flashing: Set<UUID>,
                                 swapping: UUID?) -> [Playback] {
        var mixing = playbacks
        for i in mixing.indices {
            if let level = audio?.executorLevel[mixing[i].listID] { mixing[i].level = level }
            if flashing.contains(mixing[i].listID) { mixing[i].level = 1 }
            if let solo = swapping, solo != mixing[i].listID { mixing[i].level = 0 }
        }
        return mixing
    }

    /// Phasers scaled in size and speed by audio links.
    public static func phasers(_ phasers: [Phaser], audio: AudioReactor.Output?) -> [Phaser] {
        guard let audio, !audio.phaserSize.isEmpty || !audio.phaserSpeed.isEmpty else { return phasers }
        var out = phasers
        for i in out.indices {
            if let size = audio.phaserSize[out[i].id] { out[i] = out[i].scaled(size: size) }
            if let speed = audio.phaserSpeed[out[i].id] {
                out[i].speed *= speed
                out[i].beatsPerCycle /= max(speed, 0.05)
            }
        }
        return out
    }

    /// Tracked values of `list` up to cue `index`, presets resolved: what a playback fades to.
    public static func target(of list: CueList, upTo index: Int, show: Show) -> [UUID: FixtureValues] {
        let modes = show.modes
        let pool = show.presetPool
        return list.tracked(upTo: index, modes: modes).reduce(into: [UUID: FixtureValues]()) { result, entry in
            guard let mode = modes[entry.key] else { return }
            result[entry.key] = entry.value.resolved(fixtureID: entry.key, mode: mode, presets: pool)
        }
    }

    /// The live FX after automatic build-up / audio strobe and drop / audio blinder.
    public static func effects(_ fx: LiveFX, buildUp: BeatDivision?, audioStrobe: Bool, blinder: Bool) -> LiveFX {
        var fx = fx
        if fx.strobe == nil { fx.strobe = buildUp ?? (audioStrobe ? .sixteenth : nil) }
        if blinder { fx.blinder = true }
        return fx
    }

    /// Values of the presets held by their Flash buttons, per fixture.
    public static func flashValues(_ held: Set<UUID>, pool: [UUID: Preset]) -> [(UUID, FixtureValues)] {
        held.flatMap { id in (pool[id]?.values ?? [:]).map { ($0.key, $0.value) } }
    }
}
