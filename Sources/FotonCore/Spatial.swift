import Foundation
import simd

/// Geometry for aiming moving heads in world space.
///
/// Fixture local frame (rotation = 0, hanging): the beam at pan 0 / tilt 0 points down (-Y),
/// pan rotates around the local Y axis, positive tilt swings the beam towards local +Z.
public enum Spatial {
    public static func orientation(_ rotation: Vec3) -> simd_quatd {
        let r = rotation.simd * .pi / 180
        let yaw = simd_quatd(angle: r.y, axis: SIMD3(0, 1, 0))
        let pitch = simd_quatd(angle: r.x, axis: SIMD3(1, 0, 0))
        let roll = simd_quatd(angle: r.z, axis: SIMD3(0, 0, 1))
        return yaw * pitch * roll
    }

    /// Beam direction in the fixture's local frame.
    public static func localDirection(pan: Double, tilt: Double) -> SIMD3<Double> {
        let p = pan * .pi / 180, t = tilt * .pi / 180
        return SIMD3(sin(t) * sin(p), -cos(t), sin(t) * cos(p))
    }

    /// Beam direction in world space (uses the physical angles, so pan/tilt invert is visible).
    public static func beamDirection(of fixture: Fixture) -> SIMD3<Double> {
        orientation(fixture.rotation).act(localDirection(pan: fixture.physicalPan, tilt: fixture.physicalTilt))
    }

    /// Where the beam hits the floor (y = 0), or nil if it points upward.
    public static func floorHit(of fixture: Fixture) -> SIMD3<Double>? {
        let origin = fixture.position.simd
        let dir = beamDirection(of: fixture)
        guard dir.y < -1e-6 else { return nil }
        let t = -origin.y / dir.y
        return t >= 0 ? origin + dir * t : nil
    }

    /// Pan/tilt (degrees from center) that aim the fixture at `target`, picking the solution reachable
    /// within the fixture's range and closest to its current position to avoid big swings.
    /// The geometry is solved in physical angles; the result is returned as stored (logical) values,
    /// so an inverted fixture still lands on the target.
    public static func aim(_ fixture: Fixture, at target: Vec3) -> (pan: Double, tilt: Double)? {
        let profile = fixture.profile
        guard profile.isMovingHead else { return nil }
        let toTarget = target.simd - fixture.position.simd
        guard simd_length(toTarget) > 1e-6 else { return nil }
        let d = orientation(fixture.rotation).inverse.act(simd_normalize(toTarget))

        let tilt0 = acos(min(max(-d.y, -1), 1)) * 180 / .pi
        let pan0 = atan2(d.x, d.z) * 180 / .pi
        let halfPan = profile.panRange / 2 + 1e-6
        let halfTilt = profile.tiltRange / 2 + 1e-6
        let current = (fixture.physicalPan, fixture.physicalTilt)

        var best: (pan: Double, tilt: Double)?
        var bestCost = Double.infinity
        for (basePan, tilt) in [(pan0, tilt0), (pan0 + 180, -tilt0)] {
            for k in -3...3 {
                let pan = basePan + Double(k) * 360
                // Straight down: pan is irrelevant, keep the current one.
                let candidatePan = tilt0 < 1e-3 ? current.0 : pan
                guard abs(candidatePan) <= halfPan || profile.panRange == 0, abs(tilt) <= halfTilt else { continue }
                let cost = pow(candidatePan - current.0, 2) + pow(tilt - current.1, 2)
                if cost < bestCost {
                    bestCost = cost
                    best = (profile.panRange == 0 ? 0 : candidatePan, tilt)
                }
            }
        }
        return best.map { fixture.logicalAngles(physicalPan: $0.pan, physicalTilt: $0.tilt) }
    }
}

/// Moves the spatial target along a path over time.
public enum TargetEffect: String, Codable, CaseIterable, Sendable {
    case none = "Ninguno"
    case circle = "Círculo"
    case figureEight = "Ocho"
    case line = "Barrido"

    /// Offset from the effect center at time `t` (seconds).
    public func offset(time t: Double, radius: Double, speed: Double) -> SIMD3<Double> {
        let phase = t * speed * 2 * .pi
        switch self {
        case .none: return .zero
        case .circle: return SIMD3(cos(phase), 0, sin(phase)) * radius
        case .figureEight: return SIMD3(sin(phase), 0, sin(2 * phase) / 2) * radius
        case .line: return SIMD3(sin(phase), 0, 0) * radius
        }
    }
}
