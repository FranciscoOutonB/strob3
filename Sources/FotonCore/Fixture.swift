import Foundation
import simd

/// Codable 3D vector (meters for positions, degrees for rotations). World axes: X right, Y up, Z towards the audience.
public struct Vec3: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(_ x: Double, _ y: Double, _ z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    public static let zero = Vec3(0, 0, 0)

    public var simd: SIMD3<Double> { SIMD3(x, y, z) }

    public init(_ v: SIMD3<Double>) {
        self.init(v.x, v.y, v.z)
    }
}

/// Values of one subfixture. Anything not set follows the whole fixture.
public struct CellValues: Codable, Hashable, Sendable {
    public var values: [ChannelKind: Double] = [:]
    public var pan: Double?
    public var tilt: Double?

    public init() {}

    public var isEmpty: Bool { values.isEmpty && pan == nil && tilt == nil }

    public mutating func merge(_ newer: CellValues) {
        values.merge(newer.values) { _, new in new }
        if let p = newer.pan { pan = p }
        if let t = newer.tilt { tilt = t }
    }
}

/// Live, user-controlled values of a fixture. Continuous values are normalized 0…1, pan/tilt are degrees from center.
public struct FixtureState: Codable, Hashable, Sendable {
    public var values: [ChannelKind: Double] = [
        .intensity: 0, .red: 1, .green: 1, .blue: 1, .zoom: 0.5, .focus: 0.5, .iris: 0,
    ]
    public var pan: Double = 0
    public var tilt: Double = 0
    /// Raw DMX values (0…255) for non-continuous channels, keyed by channel name.
    public var raw: [String: Int] = [:]
    /// Per-subfixture values (cell 1…n); missing values follow the whole fixture.
    public var cells: [Int: CellValues] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey { case values, pan, tilt, raw, cells }

    /// `cells` is newer; older shows don't have it.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        values = try c.decodeIfPresent([ChannelKind: Double].self, forKey: .values) ?? FixtureState().values
        pan = try c.decodeIfPresent(Double.self, forKey: .pan) ?? 0
        tilt = try c.decodeIfPresent(Double.self, forKey: .tilt) ?? 0
        raw = try c.decodeIfPresent([String: Int].self, forKey: .raw) ?? [:]
        cells = try c.decodeIfPresent([Int: CellValues].self, forKey: .cells) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(values, forKey: .values)
        try c.encode(pan, forKey: .pan)
        try c.encode(tilt, forKey: .tilt)
        try c.encode(raw, forKey: .raw)
        if !cells.isEmpty { try c.encode(cells, forKey: .cells) }
    }

    /// A cell's value of `kind`, or the whole fixture's.
    public func value(_ kind: ChannelKind, cell: Int?) -> Double {
        cell.flatMap { cells[$0]?.values[kind] } ?? self[kind]
    }

    public subscript(kind: ChannelKind) -> Double {
        get { values[kind] ?? 0 }
        set { values[kind] = min(max(newValue, 0), 1) }
    }
}

/// A DMX start address (1-based universe and address).
public struct PatchAddress: Codable, Hashable, Sendable {
    public var universe: Int
    public var address: Int

    public init(universe: Int, address: Int) {
        self.universe = universe
        self.address = address
    }
}

public struct Fixture: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    /// User fixture number (101, 102…), used by the command line. 0 = not assigned yet.
    public var number = 0
    public var name: String
    public var profile: FixtureProfile
    public var modeIndex: Int
    /// 1-based universe number.
    public var universe: Int
    /// 1-based start address.
    public var address: Int
    public var position: Vec3
    /// Mounting rotation in degrees (pitch X, yaw Y, roll Z). Zero = hanging from a truss, beam pointing down at tilt 0.
    public var rotation: Vec3
    /// Default look when nothing is playing.
    public var state = FixtureState()
    /// Marker this head aims at by default (overridden by cues and the programmer).
    public var follow: Follow = .none
    /// Reverse the pan/tilt DMX direction (fixture mounted or addressed the other way).
    /// The spatial model stays the same; only the DMX output is flipped.
    public var invertPan = false
    public var invertTilt = false
    /// Position calibration, in physical degrees added to the DMX output only: corrects a real head whose
    /// mechanical zero doesn't match the model (hung slightly rotated, different home…). The model and the
    /// visualizer keep aiming at the ideal point; only the real head is shifted.
    public var panOffset = 0.0
    public var tiltOffset = 0.0
    /// Calibration: the real head turns the other way than the model on that axis (reversed motor or DMX
    /// direction, head hung turned around…). DMX output only, like the offsets: the model, the visualizer and
    /// aiming keep the software's axes, and the real head follows them. Unlike `invertPan`/`invertTilt`
    /// (which mirror the operator's axis and move the model too), this never changes what the software shows.
    public var panReversed = false
    public var tiltReversed = false
    /// Multipatch: more DMX addresses that get exactly the same channels.
    public var extraPatches: [PatchAddress] = []
    /// Linked to another fixture (usually one of the design): this one copies what that one does, live,
    /// even if it's a different type. Values travel by function (dimmer, color, pan…).
    public var linkedTo: UUID?
    /// Drawn LED strip: the line its pixels sit on, in the fixture's own frame (meters from `position`, before
    /// `rotation`). Cells are spread evenly along it. nil for every other fixture.
    public var stripPath: [Vec3]?

    /// Has a DMX address. Unpatched fixtures (universe 0) exist in the design and the programming but don't output.
    public var isPatched: Bool { universe >= 1 && address >= 1 }

    public init(name: String, profile: FixtureProfile, modeIndex: Int = 0, universe: Int = 1, address: Int = 1,
                position: Vec3 = .zero, rotation: Vec3 = .zero) {
        self.name = name
        self.profile = profile
        self.modeIndex = min(modeIndex, max(profile.modes.count - 1, 0))
        self.universe = universe
        self.address = address
        self.position = position
        self.rotation = rotation
    }

    private enum CodingKeys: String, CodingKey {
        case id, number, name, profile, modeIndex, universe, address, position, rotation, state, follow, invertPan, invertTilt
        case extraPatches, linkedTo, panOffset, tiltOffset, panReversed, tiltReversed, stripPath
        case followsTarget // legacy Bool, before markers existed
    }

    /// Newer fields are optional so older show files keep opening.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        number = try c.decodeIfPresent(Int.self, forKey: .number) ?? 0
        name = try c.decode(String.self, forKey: .name)
        profile = try c.decode(FixtureProfile.self, forKey: .profile)
        modeIndex = try c.decode(Int.self, forKey: .modeIndex)
        universe = try c.decode(Int.self, forKey: .universe)
        address = try c.decode(Int.self, forKey: .address)
        position = try c.decode(Vec3.self, forKey: .position)
        rotation = try c.decode(Vec3.self, forKey: .rotation)
        if let follow = try c.decodeIfPresent(Follow.self, forKey: .follow) {
            self.follow = follow
        } else if try c.decodeIfPresent(Bool.self, forKey: .followsTarget) == true {
            follow = .marker(Marker.mainID)
        }
        state = try c.decodeIfPresent(FixtureState.self, forKey: .state) ?? FixtureState()
        invertPan = try c.decodeIfPresent(Bool.self, forKey: .invertPan) ?? false
        invertTilt = try c.decodeIfPresent(Bool.self, forKey: .invertTilt) ?? false
        extraPatches = try c.decodeIfPresent([PatchAddress].self, forKey: .extraPatches) ?? []
        linkedTo = try c.decodeIfPresent(UUID.self, forKey: .linkedTo)
        panOffset = try c.decodeIfPresent(Double.self, forKey: .panOffset) ?? 0
        tiltOffset = try c.decodeIfPresent(Double.self, forKey: .tiltOffset) ?? 0
        panReversed = try c.decodeIfPresent(Bool.self, forKey: .panReversed) ?? false
        tiltReversed = try c.decodeIfPresent(Bool.self, forKey: .tiltReversed) ?? false
        stripPath = try c.decodeIfPresent([Vec3].self, forKey: .stripPath)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(number, forKey: .number)
        try c.encode(name, forKey: .name)
        try c.encode(profile, forKey: .profile)
        try c.encode(modeIndex, forKey: .modeIndex)
        try c.encode(universe, forKey: .universe)
        try c.encode(address, forKey: .address)
        try c.encode(position, forKey: .position)
        try c.encode(rotation, forKey: .rotation)
        try c.encode(state, forKey: .state)
        try c.encode(follow, forKey: .follow)
        try c.encode(invertPan, forKey: .invertPan)
        try c.encode(invertTilt, forKey: .invertTilt)
        if !extraPatches.isEmpty { try c.encode(extraPatches, forKey: .extraPatches) }
        try c.encodeIfPresent(linkedTo, forKey: .linkedTo)
        if panOffset != 0 { try c.encode(panOffset, forKey: .panOffset) }
        if tiltOffset != 0 { try c.encode(tiltOffset, forKey: .tiltOffset) }
        if panReversed { try c.encode(panReversed, forKey: .panReversed) }
        if tiltReversed { try c.encode(tiltReversed, forKey: .tiltReversed) }
        try c.encodeIfPresent(stripPath, forKey: .stripPath)
    }

    public var isCalibrated: Bool { panOffset != 0 || tiltOffset != 0 || panReversed || tiltReversed }

    /// Pan/tilt the real head is sent (degrees from center): the model's physical angles with the
    /// calibration (reversal, then offset) applied. The DMX output uses this.
    public func outputAngles(physicalPan: Double, physicalTilt: Double) -> (pan: Double, tilt: Double) {
        ((panReversed ? -physicalPan : physicalPan) + panOffset,
         (tiltReversed ? -physicalTilt : physicalTilt) + tiltOffset)
    }

    public var followsTarget: Bool { follow != .none }

    /// Angles the head really takes once pan/tilt invert is applied. Faders and phasers move the
    /// stored values; the DMX output, the visualizer and aiming all work in physical angles.
    public var physicalPan: Double { invertPan ? -state.pan : state.pan }
    public var physicalTilt: Double { invertTilt ? -state.tilt : state.tilt }

    /// Stored values that produce the given physical angles.
    public func logicalAngles(physicalPan: Double, physicalTilt: Double) -> (pan: Double, tilt: Double) {
        (invertPan ? -physicalPan : physicalPan, invertTilt ? -physicalTilt : physicalTilt)
    }

    public var mode: FixtureMode { profile.modes[modeIndex] }
    public var footprint: Int { mode.channels.count }
    public var lastAddress: Int { address + footprint - 1 }

    public var beamAngle: Double {
        let p = profile
        return p.beamAngleMin + (p.beamAngleMax - p.beamAngleMin) * state[.zoom]
    }
}
