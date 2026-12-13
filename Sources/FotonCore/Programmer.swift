import Foundation

/// Attribute families, numbered like a console's preset pools (Preset 4.2 = Color preset 2).
public enum FeatureGroup: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
    case dimmer = "Dimmer"
    case position = "Posición"
    case gobo = "Gobo"
    case color = "Color"
    case beam = "Haz"
    case control = "Control"

    public var number: Int { Self.allCases.firstIndex(of: self)! + 1 }

    public init?(number: Int) {
        guard Self.allCases.indices.contains(number - 1) else { return nil }
        self = Self.allCases[number - 1]
    }
}

extension ChannelKind {
    public var feature: FeatureGroup {
        switch self {
        case .intensity: .dimmer
        case .pan, .tilt: .position
        case .gobo: .gobo
        case .red, .green, .blue, .white, .amber, .uv, .cyan, .magenta, .yellow, .lime, .coolWhite, .warmWhite, .colorWheel: .color
        case .zoom, .focus, .iris, .prism, .shutter: .beam
        case .speed, .control, .generic: .control
        }
    }
}

/// What a moving head aims at.
public enum Follow: Codable, Hashable, Sendable {
    case none
    case marker(UUID)

    public var markerID: UUID? {
        if case .marker(let id) = self { return id }
        return nil
    }
}

/// A partial set of attribute values for one fixture: what the programmer holds, what a cue changes
/// (tracking) or what a preset stores. Feature groups can point to a preset instead of holding values.
public struct FixtureValues: Codable, Hashable, Sendable {
    public var values: [ChannelKind: Double] = [:]
    public var pan: Double?
    public var tilt: Double?
    /// Raw DMX values (0…255) of non-continuous channels, by channel name.
    public var raw: [String: Int] = [:]
    public var follow: Follow?
    /// Feature groups taken from a preset. Resolved at playback, so updating the preset updates every user.
    public var presets: [FeatureGroup: UUID] = [:]
    /// Per-subfixture values.
    public var cells: [Int: CellValues] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey { case values, pan, tilt, raw, follow, presets, cells }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        values = try c.decodeIfPresent([ChannelKind: Double].self, forKey: .values) ?? [:]
        pan = try c.decodeIfPresent(Double.self, forKey: .pan)
        tilt = try c.decodeIfPresent(Double.self, forKey: .tilt)
        raw = try c.decodeIfPresent([String: Int].self, forKey: .raw) ?? [:]
        follow = try c.decodeIfPresent(Follow.self, forKey: .follow)
        presets = try c.decodeIfPresent([FeatureGroup: UUID].self, forKey: .presets) ?? [:]
        cells = try c.decodeIfPresent([Int: CellValues].self, forKey: .cells) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(values, forKey: .values)
        try c.encodeIfPresent(pan, forKey: .pan)
        try c.encodeIfPresent(tilt, forKey: .tilt)
        try c.encode(raw, forKey: .raw)
        try c.encodeIfPresent(follow, forKey: .follow)
        try c.encode(presets, forKey: .presets)
        if !cells.isEmpty { try c.encode(cells, forKey: .cells) }
    }

    public var isEmpty: Bool {
        values.isEmpty && pan == nil && tilt == nil && raw.isEmpty && follow == nil && presets.isEmpty
            && cells.values.allSatisfy(\.isEmpty)
    }

    /// Whether `kind` is set explicitly (pan and tilt included).
    public func touches(_ kind: ChannelKind) -> Bool {
        switch kind {
        case .pan: pan != nil
        case .tilt: tilt != nil
        default: values[kind] != nil
        }
    }

    /// Whether anything in `feature` is set, explicitly or through a preset.
    public func touches(_ feature: FeatureGroup, mode: FixtureMode) -> Bool {
        if presets[feature] != nil { return true }
        if values.keys.contains(where: { $0.feature == feature }) { return true }
        if cells.values.contains(where: { c in c.values.keys.contains { $0.feature == feature }
            || (feature == .position && (c.pan != nil || c.tilt != nil)) }) { return true }
        if feature == .position && (pan != nil || tilt != nil || follow != nil) { return true }
        return raw.keys.contains { name in mode.channels.first { $0.name == name }?.kind.feature == feature }
    }

    /// Removes everything in `feature` (explicit values and preset reference).
    public mutating func remove(_ feature: FeatureGroup, mode: FixtureMode) {
        presets[feature] = nil
        values = values.filter { $0.key.feature != feature }
        if feature == .position {
            pan = nil
            tilt = nil
            follow = nil
        }
        var kept: [Int: CellValues] = [:]
        for (n, var cell) in cells {
            cell.values = cell.values.filter { $0.key.feature != feature }
            if feature == .position {
                cell.pan = nil
                cell.tilt = nil
            }
            if !cell.isEmpty { kept[n] = cell }
        }
        cells = kept
        raw = raw.filter { name, _ in mode.channels.first { $0.name == name }?.kind.feature != feature }
    }

    /// Only the attributes of `feature`.
    public func filtered(to feature: FeatureGroup, mode: FixtureMode) -> FixtureValues {
        var result = self
        for other in FeatureGroup.allCases where other != feature { result.remove(other, mode: mode) }
        return result
    }

    /// Layers `newer` on top. A newer preset reference replaces this feature's explicit values;
    /// newer explicit values are applied on top of an existing reference.
    public mutating func merge(_ newer: FixtureValues, mode: FixtureMode) {
        for (feature, preset) in newer.presets {
            remove(feature, mode: mode)
            presets[feature] = preset
        }
        values.merge(newer.values) { _, new in new }
        if let p = newer.pan { pan = p }
        if let t = newer.tilt { tilt = t }
        raw.merge(newer.raw) { _, new in new }
        if let f = newer.follow { follow = f }
        for (n, cell) in newer.cells { cells[n, default: CellValues()].merge(cell) }
    }

    /// Replaces preset references with the preset's values for `fixtureID`, explicit values on top.
    public func resolved(fixtureID: UUID, mode: FixtureMode, presets pool: [UUID: Preset]) -> FixtureValues {
        guard !presets.isEmpty else { return self }
        var result = FixtureValues()
        for (feature, id) in presets.sorted(by: { $0.key.number < $1.key.number }) {
            if let stored = pool[id]?.values[fixtureID] {
                result.merge(stored.filtered(to: feature, mode: mode), mode: mode)
            }
        }
        var explicit = self
        explicit.presets = [:]
        result.merge(explicit, mode: mode)
        return result
    }

    /// Writes concrete (resolved) values into a state.
    public func applied(to state: FixtureState) -> FixtureState {
        var result = state
        for (kind, value) in values { result[kind] = value }
        if let pan { result.pan = pan }
        if let tilt { result.tilt = tilt }
        result.raw.merge(raw) { _, new in new }
        for (n, cell) in cells { result.cells[n, default: CellValues()].merge(cell) }
        return result
    }

    /// Captures every attribute of `feature` that `fixture` has, from its current state.
    public static func capture(_ fixture: Fixture, feature: FeatureGroup) -> FixtureValues {
        var v = FixtureValues()
        for channel in fixture.mode.channels where channel.kind.feature == feature && channel.fineLevel == 0 {
            switch channel.kind {
            case .pan: v.pan = fixture.state.pan
            case .tilt: v.tilt = fixture.state.tilt
            case let kind where kind.isContinuous: v.values[kind] = fixture.state[kind]
            default: v.raw[channel.name] = fixture.state.raw[channel.name] ?? channel.defaultValue
            }
        }
        if feature == .position && fixture.profile.isMovingHead { v.follow = fixture.follow }
        // Subfixtures that differ from the whole fixture.
        for (n, cell) in fixture.state.cells {
            var c = CellValues()
            c.values = cell.values.filter { $0.key.feature == feature }
            if feature == .position {
                c.pan = cell.pan
                c.tilt = cell.tilt
            }
            if !c.isEmpty { v.cells[n] = c }
        }
        return v
    }
}

/// Kept for readability where the values live in the programmer.
public typealias ProgrammerValues = FixtureValues

/// Stored values for one feature, per fixture. Cues and the programmer reference it by id.
public struct Preset: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var feature: FeatureGroup
    public var values: [UUID: FixtureValues]

    public init(name: String, feature: FeatureGroup, values: [UUID: FixtureValues]) {
        self.name = name
        self.feature = feature
        self.values = values
    }
}

/// The programmer layer: what you edit sits on top of whatever the cues are playing until you Clear it.
public struct Programmer: Hashable, Sendable {
    public private(set) var entries: [UUID: FixtureValues] = [:]

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }
    public var fixtureCount: Int { entries.count }

    public subscript(id: UUID) -> FixtureValues {
        get { entries[id] ?? FixtureValues() }
        set { entries[id] = newValue.isEmpty ? nil : newValue }
    }

    public mutating func clear() { entries = [:] }

    public mutating func clear(_ ids: some Sequence<UUID>) {
        for id in ids { entries[id] = nil }
    }

    /// Playback state plus programmer values (presets resolved), including follow.
    public func applied(to fixture: Fixture, presets: [UUID: Preset] = [:]) -> Fixture {
        guard let p = entries[fixture.id] else { return fixture }
        let resolved = p.resolved(fixtureID: fixture.id, mode: fixture.mode, presets: presets)
        var f = fixture
        f.state = resolved.applied(to: fixture.state)
        if let follow = resolved.follow { f.follow = follow }
        return f
    }
}

/// A stored, ordered selection. The order drives phaser spread.
public struct FixtureGroup: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var fixtureIDs: [UUID]

    public init(name: String, fixtureIDs: [UUID]) {
        self.name = name
        self.fixtureIDs = fixtureIDs
    }
}
