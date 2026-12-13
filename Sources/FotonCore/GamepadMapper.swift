import Foundation

/// A button of an Xbox-style (extended) gamepad.
public enum GamepadButton: String, CaseIterable, Sendable {
    case a, b, x, y
    case leftShoulder, rightShoulder
    case dpadUp, dpadDown, dpadLeft, dpadRight
    /// ≡ (Menu / Start).
    case menu
    /// ⧉ (View / Back): held, it's the shift layer.
    case view
    case leftStick, rightStick
}

/// What a gamepad press asks for: a console action, or something only the app can do.
public enum GamepadEvent: Equatable, Sendable {
    case action(RemoteAction)
    /// Aim the selected heads at the active marker (Foton on the Mac).
    case aimAtMarker
    /// Previous / next head while calibrating positions.
    case calibrationStep(Int)
}

/// Xbox gamepad → console, the same on the Mac and the iPad. Pure state, so it is tested without a controller.
///
/// - Sticks: pan/tilt of the selected heads (left coarse, right fine); LT/RT squeezed: finer.
/// - D-pad ← →: executor; ↑ ↓: its level. A GO · B back · X flash (held) · Y off.
/// - LB / RB: previous / next group (while calibrating: previous / next head).
/// - ≡: blackout. L3: home. R3: aim at the marker.
/// - Holding ⧉: A tap · B FX off · X strobe · Y blinder (held) · ↑ ↓ grand master · ← → speed.
public struct GamepadMapper: Sendable {
    /// Executor the buttons act on (1-based, like the console's numbers).
    public var executor = 1
    /// Last group selected with LB / RB (1-based; 0 = none yet).
    public var group = 0
    /// ⧉ held.
    public private(set) var shift = false
    /// The position calibration is running: LB / RB walk the heads.
    public var calibrating = false
    /// What each held button did on press, so its release undoes that even if the executor or shift changed.
    private var held: [GamepadButton: RemoteAction] = [:]

    public static let levelStep = 0.1
    public static let speedStep = 0.1
    public static let strobeDivision = BeatDivision.sixteenth

    public init() {}

    public mutating func button(_ button: GamepadButton, pressed: Bool, status: RemoteStatus) -> [GamepadEvent] {
        if button == .view {
            shift = pressed
            return []
        }
        guard pressed else {
            guard let action = held.removeValue(forKey: button) else { return [] }
            switch action {
            case .flash(let list, _): return [.action(.flash(list: list, false))]
            case .blinder: return [.action(.blinder(false))]
            default: return []
            }
        }
        let count = status.executors.count
        executor = min(max(executor, 1), max(count, 1))
        let n = executor
        let level = status.executors.indices.contains(n - 1) ? status.executors[n - 1].level : 0

        if shift {
            switch button {
            case .a: return [.action(.tap)]
            case .b: return [.action(.fxOff)]
            case .x: return [.action(.strobe(status.strobe > 0 ? nil : Self.strobeDivision))]
            case .y:
                held[.y] = .blinder(true)
                return [.action(.blinder(true))]
            case .dpadUp: return [.action(.master(Self.step(status.master, by: Self.levelStep, in: 0...1)))]
            case .dpadDown: return [.action(.master(Self.step(status.master, by: -Self.levelStep, in: 0...1)))]
            case .dpadRight: return [.action(.speed(Self.step(status.speed, by: Self.speedStep, in: 0...2)))]
            case .dpadLeft: return [.action(.speed(Self.step(status.speed, by: -Self.speedStep, in: 0...2)))]
            default: break // the rest work the same with shift held
            }
        }

        switch button {
        case .a: return count > 0 ? [.action(.go(list: n))] : []
        case .b: return count > 0 ? [.action(.back(list: n))] : []
        case .y: return count > 0 ? [.action(.off(list: n))] : []
        case .x:
            guard count > 0 else { return [] }
            held[.x] = .flash(list: n, true)
            return [.action(.flash(list: n, true))]
        case .dpadLeft:
            executor = max(n - 1, 1)
            return []
        case .dpadRight:
            executor = min(n + 1, max(count, 1))
            return []
        case .dpadUp: return count > 0 ? [.action(.level(list: n, Self.step(level, by: Self.levelStep, in: 0...1)))] : []
        case .dpadDown: return count > 0 ? [.action(.level(list: n, Self.step(level, by: -Self.levelStep, in: 0...1)))] : []
        case .leftShoulder, .rightShoulder:
            let by = button == .leftShoulder ? -1 : 1
            if calibrating { return [.calibrationStep(by)] }
            let groups = status.groups.count
            guard groups > 0 else { return [] }
            // From "none yet", RB starts at the first group and LB at the last.
            group = group == 0 ? (by > 0 ? 1 : groups) : (group - 1 + by + groups) % groups + 1
            return [.action(.group(group))]
        case .menu: return [.action(.blackout(nil))]
        case .leftStick: return calibrating ? [] : [.action(.position(pan: 0, tilt: 0))]
        case .rightStick: return calibrating ? [] : [.aimAtMarker]
        case .view: return []
        }
    }

    /// Releases everything held (controller disconnected): flashes and the blinder don't stay on.
    public mutating func releaseAll() -> [GamepadEvent] {
        let buttons = Array(held.keys)
        shift = false
        return buttons.flatMap { button($0, pressed: false, status: RemoteStatus()) }
    }

    /// Pan/tilt for one frame from both sticks, in degrees. Left stick coarse, right stick 10× finer;
    /// the triggers (0…1) slow both down further.
    public static func sticks(left: (x: Double, y: Double), right: (x: Double, y: Double), trigger: Double,
                              dt: Double, panRate: Double = 120, tiltRate: Double = 80,
                              fineFactor: Double = 0.1) -> (pan: Double, tilt: Double) {
        let scale = GamepadMath.fineScale(trigger: trigger)
        let coarsePan = GamepadMath.delta(x: left.x, y: 0, rate: panRate * scale, dt: dt).pan
        let coarseTilt = GamepadMath.delta(x: 0, y: left.y, rate: tiltRate * scale, dt: dt).tilt
        let finePan = GamepadMath.delta(x: right.x, y: 0, rate: panRate * fineFactor * scale, dt: dt).pan
        let fineTilt = GamepadMath.delta(x: 0, y: right.y, rate: tiltRate * fineFactor * scale, dt: dt).tilt
        return (coarsePan + finePan, coarseTilt + fineTilt)
    }

    /// Steps to the next multiple of `by` (0.47 + 0.1 → 0.5), so repeated presses land on round values.
    static func step(_ value: Double, by: Double, in range: ClosedRange<Double>) -> Double {
        let units = value / abs(by)
        let next = by > 0 ? (units + 1e-6).rounded(.down) + 1 : (units - 1e-6).rounded(.up) - 1
        let v = (next * abs(by) * 1000).rounded() / 1000
        return min(max(v, range.lowerBound), range.upperBound)
    }

    /// Mapping shown in the apps.
    public static let help = """
        Sticks: pan/tilt de la selección (izquierdo grueso, derecho fino; LT/RT más preciso). \
        Cruceta ← →: executor; ↑ ↓: su nivel. A GO · B atrás · X flash · Y off. \
        LB / RB: grupo anterior / siguiente. ≡ blackout. L3 home. R3 apuntar al marcador. \
        Manteniendo ⧉: A tap · B FX off · X strobe · Y blinder · ↑ ↓ grand master · ← → velocidad.
        """
}
