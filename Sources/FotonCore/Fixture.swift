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

/// Live, user-controlled values of a fixture. Continuous values are normalized 0…1, pan/tilt are degrees from center.
public struct FixtureState: Codable, Hashable, Sendable {
    public var values: [ChannelKind: Double] = [
        .intensity: 0, .red: 1, .green: 1, .blue: 1, .zoom: 0.5, .focus: 0.5, .iris: 0,
    ]
    public var pan: Double = 0
    public var tilt: Double = 0
    /// Raw DMX values (0…255) for non-continuous channels, keyed by channel name.
    public var raw: [String: Int] = [:]

    public init() {}

    public subscript(kind: ChannelKind) -> Double {
        get { values[kind] ?? 0 }
        set { values[kind] = min(max(newValue, 0), 1) }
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
