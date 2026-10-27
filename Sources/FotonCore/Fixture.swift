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
    /// When true the fixture continuously aims at the show's spatial target.
    public var followsTarget = false
    public var state = FixtureState()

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

    public var mode: FixtureMode { profile.modes[modeIndex] }
    public var footprint: Int { mode.channels.count }
    public var lastAddress: Int { address + footprint - 1 }

    public var beamAngle: Double {
        let p = profile
        return p.beamAngleMin + (p.beamAngleMax - p.beamAngleMin) * state[.zoom]
    }
}
