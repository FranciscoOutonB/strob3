import Foundation

/// Values the operator has touched for one fixture. Only set attributes override playback (LTP).
public struct ProgrammerValues: Hashable, Sendable {
    public var values: [ChannelKind: Double] = [:]
    public var pan: Double?
    public var tilt: Double?
    public var raw: [String: Int] = [:]
    public var followsTarget: Bool?

    public init() {}

    public var isEmpty: Bool {
        values.isEmpty && pan == nil && tilt == nil && raw.isEmpty && followsTarget == nil
    }

    public func applied(to state: FixtureState) -> FixtureState {
        var result = state
        for (kind, value) in values { result[kind] = value }
        if let pan { result.pan = pan }
        if let tilt { result.tilt = tilt }
        result.raw.merge(raw) { _, new in new }
        return result
    }

    /// Whether the programmer controls `kind` (pan and tilt included).
    public func touches(_ kind: ChannelKind) -> Bool {
        switch kind {
        case .pan: pan != nil
        case .tilt: tilt != nil
        default: values[kind] != nil
        }
    }
}

/// The programmer layer: what you edit sits on top of whatever the cues are playing until you Clear it.
public struct Programmer: Hashable, Sendable {
    public private(set) var entries: [UUID: ProgrammerValues] = [:]

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }
    public var fixtureCount: Int { entries.count }

    public subscript(id: UUID) -> ProgrammerValues {
        get { entries[id] ?? ProgrammerValues() }
        set { entries[id] = newValue.isEmpty ? nil : newValue }
    }

    public mutating func clear() { entries = [:] }

    public mutating func clear(_ ids: some Sequence<UUID>) {
        for id in ids { entries[id] = nil }
    }

    /// Playback state plus programmer values, including the follow flag.
    public func applied(to fixture: Fixture) -> Fixture {
        guard let p = entries[fixture.id] else { return fixture }
        var f = fixture
        f.state = p.applied(to: fixture.state)
        if let follows = p.followsTarget { f.followsTarget = follows }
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
