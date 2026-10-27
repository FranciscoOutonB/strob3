import Foundation
import simd

/// Where a marker sits and how it moves.
public struct SpatialSnapshot: Codable, Hashable, Sendable {
    public var center: Vec3
    public var effect: TargetEffect
    public var radius: Double
    public var speed: Double

    public init(center: Vec3, effect: TargetEffect = .none, radius: Double = 2, speed: Double = 0.2) {
        self.center = center
        self.effect = effect
        self.radius = radius
        self.speed = speed
    }

    public func interpolated(to other: SpatialSnapshot, _ t: Double) -> SpatialSnapshot {
        SpatialSnapshot(center: Vec3(center.simd + (other.center.simd - center.simd) * t),
                        effect: t > 0 ? other.effect : effect,
                        radius: lerp(radius, other.radius, t),
                        speed: lerp(speed, other.speed, t))
    }

    public func position(time: Double) -> Vec3 {
        Vec3(center.simd + effect.offset(time: time, radius: radius, speed: speed))
    }
}

/// A named point in space that heads can follow (singer, guitarist, center stage…).
public struct Marker: Codable, Hashable, Identifiable, Sendable {
    /// The marker every show has; legacy "follow the target" maps to it.
    public static let mainID = UUID(uuidString: "00000000-0000-0000-0000-00000000F070")!

    public var id = UUID()
    public var name: String
    /// Hue 0…1 used to draw it.
    public var hue: Double
    public var spatial: SpatialSnapshot

    public init(id: UUID = UUID(), name: String, hue: Double, spatial: SpatialSnapshot) {
        self.id = id
        self.name = name
        self.hue = hue
        self.spatial = spatial
    }

    public static func main(at center: Vec3 = Vec3(0, 1.2, 0)) -> Marker {
        Marker(id: mainID, name: "Objetivo", hue: 0.08, spatial: SpatialSnapshot(center: center))
    }
}
