import Foundation
import simd

/// Guided zero and axis check: the head goes to known poses of the software and the guide says, in words,
/// where the real beam has to be. The operator fixes the zero with the offsets and the sense of each axis
/// with `panReversed` / `tiltReversed`, so the real head follows the software's axes from its starting point.
public enum CalibrationGuide {
    public enum Step: Int, CaseIterable, Sendable {
        /// Software 0/0: the beam straight along the head's axis (down when hung). Fix the tilt offset.
        case zero
        /// Tilt only: which way the beam leans. Wrong side → reverse tilt; rotated → pan offset.
        case tilt
        /// Pan from there: which way the beam turns. Opposite → reverse pan.
        case pan
        case done

        public var title: String {
            switch self {
            case .zero: "1 · Punto 0"
            case .tilt: "2 · Hacia dónde inclina"
            case .pan: "3 · Sentido del pan"
            case .done: "Listo"
            }
        }
    }

    public static let probeTilt = 45.0
    public static let probePan = 45.0

    /// Pose of the step in the model's physical degrees.
    public static func pose(_ step: Step) -> (pan: Double, tilt: Double) {
        switch step {
        case .zero: (0, 0)
        case .tilt: (0, probeTilt)
        case .pan, .done: (probePan, probeTilt)
        }
    }

    /// World beam direction the software expects at that pose (model angles, calibration excluded).
    public static func direction(_ f: Fixture, pan: Double, tilt: Double) -> SIMD3<Double> {
        Spatial.orientation(f.rotation).act(Spatial.localDirection(pan: pan, tilt: tilt))
    }

    /// Where that beam meets the floor, if it goes down.
    public static func floorPoint(_ f: Fixture, pan: Double, tilt: Double) -> SIMD3<Double>? {
        let dir = direction(f, pan: pan, tilt: tilt)
        guard dir.y < -1e-6 else { return nil }
        let t = -f.position.y / dir.y
        return t >= 0 ? f.position.simd + dir * t : nil
    }

    /// Horizontal direction in stage words (x: left → right, +z towards the audience).
    public static func words(dx: Double, dz: Double) -> String {
        let length = (dx * dx + dz * dz).squareRoot()
        guard length > 1e-9 else { return "en el mismo lugar" }
        var parts: [String] = []
        if dz / length > 0.38 { parts.append("hacia el público (+z)") }
        if dz / length < -0.38 { parts.append("hacia el fondo (−z)") }
        if dx / length > 0.38 { parts.append("a la derecha (+x)") }
        if dx / length < -0.38 { parts.append("a la izquierda (−x)") }
        return parts.joined(separator: " y ")
    }

    /// What the real beam has to do at this step, in words.
    public static func expectation(_ f: Fixture, _ step: Step) -> String {
        switch step {
        case .zero:
            let dir = direction(f, pan: 0, tilt: 0)
            let vertical = dir.y < -0.9 ? "recto hacia abajo" : dir.y > 0.9 ? "recto hacia arriba"
                : "a lo largo del eje de la cabeza (" + words(dx: dir.x, dz: dir.z) + ")"
            var text = "Debe apuntar \(vertical)"
            if let p = floorPoint(f, pan: 0, tilt: 0) {
                text += String(format: ", al piso justo debajo (x %.1f, z %.1f m)", p.x, p.z)
            }
            return text + ". Corrige el tilt hasta que quede así."
        case .tilt:
            let pose = pose(.tilt)
            let dir = direction(f, pan: pose.pan, tilt: pose.tilt)
            var text = "Inclinado \(Int(probeTilt))°, debe ir " + words(dx: dir.x, dz: dir.z)
            if let p = floorPoint(f, pan: pose.pan, tilt: pose.tilt) {
                text += String(format: " y caer en x %.1f, z %.1f m", p.x, p.z)
            }
            return text + "."
        case .pan:
            let from = pose(.tilt), to = pose(.pan)
            let a = floorPoint(f, pan: from.pan, tilt: from.tilt) ?? direction(f, pan: from.pan, tilt: from.tilt)
            let b = floorPoint(f, pan: to.pan, tilt: to.tilt) ?? direction(f, pan: to.pan, tilt: to.tilt)
            return "Al girar el pan +\(Int(probePan))°, el haz debe moverse " + words(dx: b.x - a.x, dz: b.z - a.z) + "."
        case .done:
            return "Esta cabeza ya sigue los ejes del software. Afina con «Al marcador» si hace falta."
        }
    }
}
