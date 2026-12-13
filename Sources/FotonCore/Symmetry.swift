import Foundation

/// Symmetric programming: while mirroring, the heads on one side of the group get the pan (and/or tilt)
/// moves reversed, so both sides move as mirror images. Only the values being programmed change;
/// the fixtures and the cues already stored stay as they are.
public enum Symmetry {
    /// Heads left of the middle of the group's width (x). Heads within `tolerance` of the middle aren't
    /// mirrored; a group with no width has no sides.
    public static func mirroredSide(_ fixtures: [Fixture], tolerance: Double = 0.05) -> Set<UUID> {
        let xs = fixtures.map(\.position.x)
        guard let lo = xs.min(), let hi = xs.max(), hi - lo > tolerance * 2 else { return [] }
        let middle = (lo + hi) / 2
        return Set(fixtures.filter { $0.position.x < middle - tolerance }.map(\.id))
    }

    /// The pan/tilt (absolute or delta) a head gets, mirrored if it is on the mirrored side.
    public static func apply(pan: Double, tilt: Double, mirrored: Bool, mirrorPan: Bool, mirrorTilt: Bool)
        -> (pan: Double, tilt: Double) {
        (mirrored && mirrorPan ? -pan : pan, mirrored && mirrorTilt ? -tilt : tilt)
    }
}
