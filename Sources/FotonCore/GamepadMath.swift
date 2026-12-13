import Foundation

/// Turns raw gamepad sticks into smooth pan/tilt speeds.
public enum GamepadMath {
    /// One stick axis (−1…1) → −1…1 with a dead zone (drifting sticks rest slightly off center) and a
    /// squared curve, so small deflections are fine and full deflection is fast.
    public static func shape(_ value: Double, deadZone: Double = 0.15) -> Double {
        let v = min(max(value, -1), 1)
        let magnitude = abs(v)
        guard magnitude > deadZone else { return 0 }
        let t = (magnitude - deadZone) / (1 - deadZone)
        return (v < 0 ? -1 : 1) * t * t
    }

    /// Fine mode from a trigger (0…1): released = 1, fully pressed = `fine` (10× slower by default),
    /// in between proportional, so half a squeeze is half way to fine.
    public static func fineScale(trigger: Double, fine: Double = 0.1, deadZone: Double = 0.05) -> Double {
        let t = min(max(trigger, 0), 1)
        guard t > deadZone else { return 1 }
        let k = (t - deadZone) / (1 - deadZone)
        return 1 - (1 - fine) * k
    }

    /// Pan/tilt delta in degrees for one frame: `rate` degrees per second at full deflection.
    public static func delta(x: Double, y: Double, rate: Double, dt: Double) -> (pan: Double, tilt: Double) {
        let step = rate * min(max(dt, 0), 0.1) // a stalled frame doesn't jump
        return (shape(x) * step, shape(y) * step)
    }
}
