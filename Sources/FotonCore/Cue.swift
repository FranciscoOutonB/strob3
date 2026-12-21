import Foundation

/// Fade/delay override for one feature group in a cue.
public struct CueTiming: Codable, Hashable, Sendable {
    public var fade: Double?
    public var delay: Double?

    public init(fade: Double? = nil, delay: Double? = nil) {
        self.fade = fade
        self.delay = delay
    }
}

/// A step in a cue list. With tracking it only stores what changes; earlier values carry on.
public struct Cue: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    /// Cue number as shown and typed (1, 1.5, 2…). Lists keep their cues sorted by it.
    public var number: Double = 0
    public var name: String
    public var fade: Double = 2
    public var delay: Double = 0
    /// Extra delay spread across `order`: the first fixture starts at `delay`, the last at `delay + spread`.
    public var spread: Double = 0
    public var featureTiming: [FeatureGroup: CueTiming] = [:]
    /// Changes per fixture (may reference presets).
    public var values: [UUID: FixtureValues] = [:]
    /// Fixture order for `spread` (the selection order when stored).
    public var order: [UUID] = []
    /// Marker moves, if the cue changes any.
    public var markers: [UUID: SpatialSnapshot] = [:]
    /// Phasers running from this cue on; nil keeps whatever was running.
    public var phasers: [UUID]?

    public init(name: String, fade: Double = 2, values: [UUID: FixtureValues] = [:], order: [UUID] = [],
                markers: [UUID: SpatialSnapshot] = [:], phasers: [UUID]? = nil) {
        self.name = name
        self.fade = fade
        self.values = values
        self.order = order
        self.markers = markers
        self.phasers = phasers
    }

    private enum CodingKeys: String, CodingKey {
        case id, number, name, fade, delay, spread, featureTiming, values, order, markers, phasers
    }

    /// Fields added later are optional so older shows keep opening.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        number = try c.decodeIfPresent(Double.self, forKey: .number) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Cue"
        fade = try c.decodeIfPresent(Double.self, forKey: .fade) ?? 2
        delay = try c.decodeIfPresent(Double.self, forKey: .delay) ?? 0
        spread = try c.decodeIfPresent(Double.self, forKey: .spread) ?? 0
        featureTiming = try c.decodeIfPresent([FeatureGroup: CueTiming].self, forKey: .featureTiming) ?? [:]
        values = try c.decodeIfPresent([UUID: FixtureValues].self, forKey: .values) ?? [:]
        order = try c.decodeIfPresent([UUID].self, forKey: .order) ?? []
        markers = try c.decodeIfPresent([UUID: SpatialSnapshot].self, forKey: .markers) ?? [:]
        phasers = try c.decodeIfPresent([UUID].self, forKey: .phasers)
    }

    /// "1", "1.5", "2.25".
    public static func format(_ number: Double) -> String {
        number.formatted(.number.precision(.fractionLength(0...3)).grouping(.never))
    }

    public var numberText: String { Self.format(number) }

    public func timing(for feature: FeatureGroup) -> (fade: Double, delay: Double) {
        let o = featureTiming[feature]
        return (o?.fade ?? fade, o?.delay ?? delay)
    }

    /// Spread delay of one fixture.
    public func fixtureDelay(_ id: UUID) -> Double {
        guard spread > 0, order.count > 1, let i = order.firstIndex(of: id) else { return 0 }
        return spread * Double(i) / Double(order.count - 1)
    }

    /// Time until every attribute of `features` has finished.
    public func totalTime(for features: Set<FeatureGroup>) -> Double {
        let longest = features.map { timing(for: $0) }.map { $0.fade + $0.delay }.max() ?? 0
        return longest + spread
    }

    /// Feature groups this cue changes.
    public func features(modes: [UUID: FixtureMode]) -> Set<FeatureGroup> {
        var result = Set<FeatureGroup>()
        for (id, v) in values {
            guard let mode = modes[id] else { continue }
            for f in FeatureGroup.allCases where v.touches(f, mode: mode) { result.insert(f) }
        }
        if !markers.isEmpty { result.insert(.position) }
        return result
    }
}

/// A cue list played by an executor.
public struct CueList: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var cues: [Cue] = []

    public init(id: UUID = UUID(), name: String, cues: [Cue] = []) {
        self.id = id
        self.name = name
        self.cues = cues
        normalizeNumbers()
    }

    private enum CodingKeys: String, CodingKey { case id, name, cues }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Lista"
        cues = try c.decodeIfPresent([Cue].self, forKey: .cues) ?? []
        normalizeNumbers()
    }

    /// Cues without a number (older shows) get 1, 2, 3… in their current order; then sorts by number.
    public mutating func normalizeNumbers() {
        if cues.contains(where: { $0.number <= 0 }) || Set(cues.map(\.number)).count != cues.count {
            for i in cues.indices { cues[i].number = Double(i + 1) }
        }
        cues.sort { $0.number < $1.number }
    }

    /// Renumbers 1, 2, 3… keeping the order.
    public mutating func renumber() {
        for i in cues.indices { cues[i].number = Double(i + 1) }
    }

    public func index(ofNumber number: Double) -> Int? {
        cues.firstIndex { abs($0.number - number) < 1e-6 }
    }

    /// Number for a cue inserted right after `index` (or at the end): the next whole number if free,
    /// otherwise halfway to the following cue.
    public func numberAfter(_ index: Int?) -> Double {
        guard let index, cues.indices.contains(index) else { return (cues.last?.number ?? 0).rounded(.down) + 1 }
        let current = cues[index].number
        guard index + 1 < cues.count else { return current.rounded(.down) + 1 }
        let next = cues[index + 1].number
        let whole = current.rounded(.down) + 1
        if whole < next { return whole }
        return ((current + next) / 2 * 1000).rounded() / 1000
    }

    /// Inserts keeping the list sorted by number; returns the new index.
    @discardableResult
    public mutating func insert(_ cue: Cue) -> Int {
        let i = cues.firstIndex { $0.number > cue.number } ?? cues.count
        cues.insert(cue, at: i)
        return i
    }

    /// Tracked values at `index`: every cue up to it layered in order.
    public func tracked(upTo index: Int, modes: [UUID: FixtureMode]) -> [UUID: FixtureValues] {
        var result: [UUID: FixtureValues] = [:]
        for cue in cues.prefix(index + 1) {
            for (id, values) in cue.values {
                guard let mode = modes[id] else { continue }
                result[id, default: FixtureValues()].merge(values, mode: mode)
            }
        }
        return result
    }

    /// Last known state of each marker at `index`.
    public func trackedMarkers(upTo index: Int) -> [UUID: SpatialSnapshot] {
        cues.prefix(index + 1).reduce(into: [:]) { result, cue in result.merge(cue.markers) { _, new in new } }
    }

    /// Phasers that should be running at `index` (nil if no cue up to it says).
    public func trackedPhasers(upTo index: Int) -> [UUID]? {
        cues.prefix(index + 1).last { $0.phasers != nil }?.phasers
    }

    /// Phasers this list controls: the ones any of its cues runs. A GO or Off on this executor starts and
    /// stops only these, so executors of different groups never switch off each other's phasers.
    public var ownedPhasers: Set<UUID> {
        Set(cues.flatMap { $0.phasers ?? [] })
    }

    /// Running state of `phasers` after a GO to `index`: this list's phasers follow the cue, the rest are left as they are.
    public func phaserStates(upTo index: Int, _ phasers: [Phaser]) -> [Phaser] {
        guard let running = trackedPhasers(upTo: index).map(Set.init) else { return phasers }
        let owned = ownedPhasers
        return phasers.map { p in
            var p = p
            if owned.contains(p.id) { p.running = running.contains(p.id) }
            return p
        }
    }

    /// Running state of `phasers` after this executor is switched off: its phasers stop.
    public func phaserStatesAfterOff(_ phasers: [Phaser]) -> [Phaser] {
        let owned = ownedPhasers
        return phasers.map { p in
            var p = p
            if owned.contains(p.id) { p.running = false }
            return p
        }
    }
}

extension FixtureState {
    /// Linear blend towards `other`. Continuous values and pan/tilt fade;
    /// raw channels (gobos, wheels, shutter…) snap to the target as soon as the fade starts.
    public func interpolated(to other: FixtureState, _ t: Double) -> FixtureState {
        var result = self
        for key in Set(values.keys).union(other.values.keys) {
            let a = values[key] ?? other.values[key] ?? 0
            let b = other.values[key] ?? a
            result.values[key] = lerp(a, b, t)
        }
        result.pan = lerp(pan, other.pan, t)
        result.tilt = lerp(tilt, other.tilt, t)
        if t > 0 { result.raw.merge(other.raw) { _, new in new } }
        return result
    }
}

/// Runtime state of one executor playing a cue list.
public struct Playback: Sendable {
    public let listID: UUID
    public private(set) var cueIndex: Int?
    /// Executor fader: scales this playback's dimmer (HTP).
    public var level: Double = 1
    /// Last-takes-precedence order between playbacks; higher wins.
    public private(set) var priority = 0
    private var cue: Cue?
    private var from: [UUID: FixtureValues] = [:]
    private var to: [UUID: FixtureValues] = [:]
    private var start = 0.0
    private var duration = 0.0

    public init(listID: UUID) {
        self.listID = listID
    }

    public var isActive: Bool { cueIndex != nil }
    public var currentCue: Cue? { cue }

    /// Starts the transition to cue `index`.
    /// - Parameters:
    ///   - target: tracked values for that cue, presets resolved.
    ///   - visible: what each fixture shows right now (start point for attributes this playback didn't own yet).
    public mutating func go(to index: Int, cue: Cue, target: [UUID: FixtureValues], visible: [UUID: FixtureState],
                            modes: [UUID: FixtureMode], time: Double, priority: Int) {
        var start: [UUID: FixtureValues] = [:]
        let current = values(at: time, modes: modes)
        for (id, wanted) in target {
            var s = current[id] ?? FixtureValues()
            let shown = visible[id] ?? FixtureState()
            for kind in wanted.values.keys where s.values[kind] == nil {
                // Dimmer is HTP: fade in from this playback's own zero, not from what others show.
                s.values[kind] = kind == .intensity ? 0 : shown[kind]
            }
            if wanted.pan != nil, s.pan == nil { s.pan = shown.pan }
            if wanted.tilt != nil, s.tilt == nil { s.tilt = shown.tilt }
            // Cells fade from what each one shows now.
            for (n, cell) in wanted.cells {
                var c = s.cells[n] ?? CellValues()
                for kind in cell.values.keys where c.values[kind] == nil {
                    c.values[kind] = shown.value(kind, cell: n)
                }
                if cell.tilt != nil, c.tilt == nil { c.tilt = shown.cells[n]?.tilt ?? shown.tilt }
                if cell.pan != nil, c.pan == nil { c.pan = shown.cells[n]?.pan ?? shown.pan }
                s.cells[n] = c
            }
            start[id] = s
        }
        // Fixtures this playback lit but the new cue doesn't track: fade their dimmer out.
        var target = target
        for (id, old) in current where old.values[.intensity] != nil && target[id]?.values[.intensity] == nil {
            start[id, default: old].values[.intensity] = old.values[.intensity]
            target[id, default: FixtureValues()].values[.intensity] = 0
        }
        var features = cue.features(modes: modes)
        if target.values.contains(where: { $0.values[.intensity] != nil }) { features.insert(.dimmer) }
        self.duration = cue.totalTime(for: features)
        self.cue = cue
        self.cueIndex = index
        self.from = start
        self.to = target
        self.start = time
        self.priority = priority
    }

    /// Keeps playing the same cue after the list was reordered or renumbered.
    public mutating func relabel(index: Int, cue: Cue) {
        guard cueIndex != nil else { return }
        cueIndex = index
        self.cue = cue
    }

    public mutating func release() {
        cueIndex = nil
        cue = nil
        from = [:]
        to = [:]
    }

    /// Overall progress 0…1 of the running transition.
    public func progress(at time: Double) -> Double {
        guard cue != nil else { return 1 }
        return duration > 0 ? min(max((time - start) / duration, 0), 1) : 1
    }

    public func isFading(at time: Double) -> Bool { progress(at: time) < 1 }

    /// Current values per fixture, honouring per-feature fade/delay and the fixture spread.
    public func values(at time: Double, modes: [UUID: FixtureMode]) -> [UUID: FixtureValues] {
        guard let cue else { return [:] }
        let elapsed = time - start
        func amount(_ feature: FeatureGroup, _ id: UUID) -> Double {
            let (fade, delay) = cue.timing(for: feature)
            let t = elapsed - delay - cue.fixtureDelay(id)
            guard fade > 0 else { return t >= 0 ? 1 : 0 }
            let x = min(max(t / fade, 0), 1)
            return x * x * (3 - 2 * x)
        }
        var result: [UUID: FixtureValues] = [:]
        for (id, target) in to {
            let a = from[id] ?? FixtureValues()
            var v = FixtureValues()
            for (kind, b) in target.values {
                let p = amount(kind.feature, id)
                v.values[kind] = lerp(a.values[kind] ?? b, b, p)
            }
            let position = amount(.position, id)
            if let b = target.pan { v.pan = lerp(a.pan ?? b, b, position) }
            if let b = target.tilt { v.tilt = lerp(a.tilt ?? b, b, position) }
            v.follow = position > 0 ? target.follow : a.follow ?? target.follow
            for (n, cell) in target.cells {
                let from = a.cells[n] ?? CellValues()
                var c = CellValues()
                for (kind, b) in cell.values {
                    c.values[kind] = lerp(from.values[kind] ?? b, b, amount(kind.feature, id))
                }
                if let b = cell.tilt { c.tilt = lerp(from.tilt ?? b, b, position) }
                if let b = cell.pan { c.pan = lerp(from.pan ?? b, b, position) }
                v.cells[n] = c
            }
            if let mode = modes[id] {
                for (name, b) in target.raw {
                    let feature = mode.channels.first { $0.name == name }?.kind.feature ?? .control
                    v.raw[name] = amount(feature, id) > 0 ? b : a.raw[name] ?? b
                }
            }
            result[id] = v
        }
        return result
    }
}

/// Combines playbacks over the fixtures' default looks: dimmer HTP (scaled by each executor), the rest LTP.
public enum Mixer {
    public static func mix(_ fixtures: [Fixture], playbacks: [Playback], time: Double) -> [Fixture] {
        let active = playbacks.filter(\.isActive).sorted { $0.priority < $1.priority }
        guard !active.isEmpty else { return fixtures }
        let modes = Dictionary(fixtures.map { ($0.id, $0.mode) }, uniquingKeysWith: { a, _ in a })
        let layers = active.map { ($0.level, $0.values(at: time, modes: modes)) }
        return fixtures.map { fixture in
            var f = fixture
            var dimmer: Double?
            for (level, values) in layers {
                guard var v = values[f.id] else { continue }
                if let d = v.values.removeValue(forKey: .intensity) {
                    dimmer = max(dimmer ?? 0, d * level)
                }
                f.state = v.applied(to: f.state)
                if let follow = v.follow { f.follow = follow }
            }
            if let dimmer { f.state[.intensity] = dimmer }
            return f
        }
    }
}

// MARK: - Legacy (shows saved before tracking cue lists)

/// Cue format used before tracking: a full snapshot per fixture, plus an optional target snapshot.
struct LegacyCue: Decodable {
    struct Entry: Decodable {
        var fixtureID: UUID
        var state: FixtureState
        var followsTarget: Bool
    }

    var id: UUID
    var name: String
    var fadeTime: Double
    var entries: [Entry]
    var spatial: SpatialSnapshot?
    var phasers: [UUID]?

    /// Old cues without spatial data were presets fired on top of the cue list.
    var wasPreset: Bool { spatial == nil }

    var converted: Cue {
        var cue = Cue(name: name, fade: fadeTime)
        cue.id = id
        for e in entries {
            var v = FixtureValues()
            v.values = e.state.values
            v.pan = e.state.pan
            v.tilt = e.state.tilt
            v.raw = e.state.raw
            v.follow = e.followsTarget ? .marker(Marker.mainID) : Follow.none
            cue.values[e.fixtureID] = v
        }
        cue.order = entries.map(\.fixtureID)
        if let spatial { cue.markers = [Marker.mainID: spatial] }
        cue.phasers = phasers
        return cue
    }
}

@inline(__always) func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
