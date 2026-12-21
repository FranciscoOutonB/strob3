import Foundation

/// A console operation independent of the surface that initiated it.
public enum ConsoleCommand: Equatable, Sendable {
    case go(list: Int?)
    case back(list: Int?)
    case off(list: Int?)
    case gotoCue(Double, list: Int?)
    case clear
    case tap
    case setBPM(Double)
    /// nil toggles.
    case blackout(Bool?)
    case highlight(Bool?)
    case master(Double)
    case level(list: Int, Double)
    case preset(feature: Int, number: Int)
    case group(Int)
    case command(String)
    /// Executor flash: full level while held (true = pressed).
    case flash(list: Int, Bool)
    /// Executor swap: only this executor's dimmer while held.
    case swap(list: Int, Bool)
    case strobe(BeatDivision?)
    /// nil toggles; momentary buttons send true/false.
    case blinder(Bool?)
    case chase(BeatDivision?)
    /// Intensity hit on every step (nil = off).
    case pulse(BeatDivision?)
    /// Random fixtures lit on every step (nil = off).
    case sparkle(BeatDivision?)
    /// Everything in the FX scope dark; nil toggles.
    case kill(Bool?)
    /// Everything in the FX scope at full in a color (nil = off).
    case colorFlash(FlashColor?)
    case fxOff
    /// Speed master of phasers and marker movements (0…2, 1 = normal).
    case speed(Double)
    /// The sender wants state feedback.
    case subscribe
    /// Keep-alive: Foton answers /foton/pong so the client knows it's still there.
    case ping
    /// Intensity of one fixture (by its user number) in the programmer, without changing the selection.
    case fixtureLevel(number: Int, Double)
    /// Selects a fixture by number: alone, or added to / removed from the selection (`add`).
    case selectFixture(number: Int, add: Bool)
    case selectNone
    /// Sets a parameter of the selection (`RemoteStatus.Param.id`) to 0…1.
    case param(String, Double)
    /// Moves the selected heads by pan/tilt degrees, keeping their spread and mirroring (XY pad drag).
    case nudge(pan: Double, tilt: Double)
    /// Puts every selected head at pan/tilt degrees from center, mirrored ones at the mirror image (pad double tap).
    case position(pan: Double, tilt: Double)
    /// Symmetric programming: the left half of the selection moves as a mirror image.
    case mirror(pan: Bool, tilt: Bool)
    /// Color of the selection (0…1 RGB). With `useWhite`, RGBW fixtures put the common part on white.
    case color(r: Double, g: Double, b: Double, useWhite: Bool)
    /// Stores the selection in the preset pool of a feature (4 = Color).
    case storePreset(feature: Int)
}

/// The host owns UI observation, undo and device-specific editing. Dispatch is
/// synchronous on its owning thread, including for continuous fader input.
public protocol ConsoleTarget: AnyObject {
    var show: Show { get }
    var selectedListID: UUID? { get }
    var grandMaster: Double { get set }
    var speedMaster: Double { get set }
    var blackout: Bool { get set }
    var highlight: Bool { get set }
    var mirrorPan: Bool { get set }
    var mirrorTilt: Bool { get set }
    var liveFX: LiveFX { get set }
    var chaseOrder: [UUID] { get }

    func go(list: UUID?)
    func back(list: UUID?)
    func off(list: UUID?)
    func fire(list: UUID, index: Int, fadeOverride: Double?)
    func setLevel(of id: UUID, _ value: Double)
    func setFlash(_ id: UUID, _ on: Bool)
    func setSwap(_ id: UUID, _ on: Bool)
    func tap()
    func setBPM(_ bpm: Double)
    func clearProgrammer()
    func recallPreset(_ id: UUID)
    func selectGroup(_ id: UUID, additive: Bool)
    func remoteSelect(_ id: UUID, add: Bool)
    func remoteSelectNone()
    func setIntensity(of id: UUID, _ value: Double)
    var selectedFixtures: [Fixture] { get }
    func program(_ change: (inout ProgrammerValues, Fixture) -> Void)
    func visibleState(of fixture: Fixture) -> FixtureState
    func setSelectionColor(_ color: RGB, useWhite: Bool)
    func nudgeSelected(pan: Double, tilt: Double)
    func positionSelected(pan: Double, tilt: Double)
    func executeLine(_ line: String)
    func recordPreset(_ group: FeatureGroup)
}

extension ConsoleCommand {
    /// Local controls retain stable IDs when lists are reordered. Numbered
    /// controls resolve a 1-based target once before entering this same path.
    public enum Executor {
        case go, back, off
        case gotoCue(Double)
        case fire(index: Int)
        case level(Double)
        case flash(Bool), swap(Bool)
    }
}

extension ConsoleTarget {
    public func listID(number: Int?) -> UUID? {
        let lists = show.cueLists
        guard let number else {
            return lists.first { $0.id == selectedListID }?.id ?? lists.first?.id
        }
        guard number > 0, number <= lists.count else { return nil }
        return lists[number - 1].id
    }

    public func execute(_ command: ConsoleCommand.Executor, on id: UUID) {
        guard let list = show.cueLists.first(where: { $0.id == id }) else { return }
        switch command {
        case .go: go(list: id)
        case .back: back(list: id)
        case .off: off(list: id)
        case .fire(let index):
            guard list.cues.indices.contains(index) else { return }
            fire(list: id, index: index, fadeOverride: nil)
        case .gotoCue(let number):
            guard number.isFinite, let index = list.index(ofNumber: number) else { return }
            fire(list: id, index: index, fadeOverride: nil)
        case .level(let value):
            if value.isFinite { setLevel(of: id, min(max(value, 0), 1)) }
        case .flash(let on): setFlash(id, on)
        case .swap(let on): setSwap(id, on)
        }
    }

    public func dispatch(_ command: ConsoleCommand) {
        func executor(_ action: ConsoleCommand.Executor, _ number: Int?) {
            guard let id = listID(number: number) else { return }
            execute(action, on: id)
        }
        func unit(_ value: Double) -> Double { min(max(value, 0), 1) }

        switch command {
        case .go(let n): executor(.go, n)
        case .back(let n): executor(.back, n)
        case .off(let n): executor(.off, n)
        case .gotoCue(let cue, let n): executor(.gotoCue(cue), n)
        case .level(let n, let value): executor(.level(value), n)
        case .flash(let n, let on): executor(.flash(on), n)
        case .swap(let n, let on): executor(.swap(on), n)
        case .clear: clearProgrammer()
        case .tap: tap()
        case .setBPM(let bpm): if bpm.isFinite { setBPM(bpm) }
        case .blackout(let on): blackout = on ?? !blackout
        case .highlight(let on): highlight = on ?? !highlight
        case .master(let value): if value.isFinite { grandMaster = unit(value) }
        case .speed(let value): if value.isFinite { speedMaster = min(max(value, 0), 2) }
        case .preset(let feature, let number):
            guard let group = FeatureGroup(number: feature) else { return }
            let pool = show.presets(for: group)
            guard number > 0, number <= pool.count else { return }
            recallPreset(pool[number - 1].id)
        case .group(let n):
            let groups = show.groups
            guard n > 0, n <= groups.count else { return }
            selectGroup(groups[n - 1].id, additive: false)
        case .command(let line): executeLine(line)
        case .storePreset(let feature):
            if let group = FeatureGroup(number: feature) { recordPreset(group) }
        case .strobe(let division): liveFX.strobe = division
        case .blinder(let on): liveFX.blinder = on ?? !liveFX.blinder
        case .chase(let division):
            liveFX.chase = division
            liveFX.chaseFixtures = division == nil ? [] : chaseOrder
        case .pulse(let division): liveFX.pulse = division
        case .sparkle(let division): liveFX.sparkle = division
        case .kill(let on): liveFX.kill = on ?? !liveFX.kill
        case .colorFlash(let color): liveFX.colorFlash = color
        case .fxOff:
            var reset = LiveFX()
            reset.strobeDuty = liveFX.strobeDuty
            liveFX = reset
        case .fixtureLevel(let number, let value):
            guard value.isFinite, let f = show.fixtures.first(where: { $0.number == number }) else { return }
            setIntensity(of: f.id, unit(value))
        case .selectFixture(let number, let add):
            if let f = show.fixtures.first(where: { $0.number == number }) { remoteSelect(f.id, add: add) }
        case .selectNone: remoteSelectNone()
        case .param(let id, let value):
            guard let parameter = ConsoleCommand.Parameter(id) else { return }
            setParameter(parameter, value, perFixtureRange: false)
        case .nudge(let pan, let tilt):
            if pan.isFinite && tilt.isFinite { nudgeSelected(pan: pan, tilt: tilt) }
        case .position(let pan, let tilt):
            if pan.isFinite && tilt.isFinite { positionSelected(pan: pan, tilt: tilt) }
        case .color(let r, let g, let b, let useWhite):
            guard r.isFinite, g.isFinite, b.isFinite else { return }
            setSelectionColor(RGB(unit(r), unit(g), unit(b)), useWhite: useWhite)
        case .mirror(let pan, let tilt):
            mirrorPan = pan
            mirrorTilt = tilt
        case .subscribe, .ping: break // Handled by the transport.
        }
    }
}

extension ConsoleCommand {
    public enum Parameter: Equatable, Sendable {
        case kind(ChannelKind), pan, tilt, raw(String)

        public init?(_ id: String) {
            switch id {
            case "pan": self = .pan
            case "tilt": self = .tilt
            default:
                if id.hasPrefix("k:"), let kind = ChannelKind(rawValue: String(id.dropFirst(2))) {
                    self = .kind(kind)
                } else if id.hasPrefix("raw:"), id.count > 4 {
                    self = .raw(String(id.dropFirst(4)))
                } else {
                    return nil
                }
            }
        }
    }
}

extension ConsoleTarget {
    /// A physical fader spans each fixture's range. The remote displays degrees
    /// from the first head and asks the other heads for that same angle.
    public func setParameter(_ parameter: ConsoleCommand.Parameter, _ value: Double, perFixtureRange: Bool) {
        guard value.isFinite else { return }
        let v = min(max(value, 0), 1)
        switch parameter {
        case .kind(let kind):
            program { p, f in
                if kind == .intensity || f.mode.has(kind) { p.values[kind] = v }
            }
        case .raw(let name):
            program { p, f in
                if f.mode.channels.contains(where: { $0.name == name }) {
                    p.raw[name] = Int((v * 255).rounded())
                }
            }
        case .pan, .tilt:
            let pan = parameter == .pan
            let axis: ChannelKind = pan ? .pan : .tilt
            let reference = perFixtureRange ? nil : selectedFixtures.first { $0.mode.has(axis) }
            program { p, f in
                guard f.mode.has(axis) else { return }
                let profile = reference?.profile ?? f.profile
                let degrees = (v - 0.5) * (pan ? profile.panRange : profile.tiltRange)
                if !perFixtureRange {
                    let state = self.visibleState(of: f)
                    if p.pan == nil { p.pan = state.pan }
                    if p.tilt == nil { p.tilt = state.tilt }
                    p.follow = Follow.none
                }
                if pan { p.pan = degrees } else { p.tilt = degrees }
            }
        }
    }
}
