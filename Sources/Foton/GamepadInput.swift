import FotonCore
import Foundation

/// Xbox (or any extended) gamepad on Foton: the shared `GamepadDriver` / `GamepadMapper` (same buttons as the
/// iPad), plus what only the Mac does: aim at the marker and the position calibration.
///
/// macOS only delivers gamepad input to the app in front.
@MainActor @Observable
final class GamepadInput {
    let driver = GamepadDriver()

    /// Name of the connected gamepad, nil when none.
    var connected: String? { driver.connected }
    /// A trigger is held: fine mode (shown next to the pad).
    var fineActive: Bool { driver.fineActive }

    /// Set by the calibration view while a session runs: the sticks go to it instead of the selection,
    /// and LB / RB walk the heads.
    struct CalibrationTarget {
        var nudge: (_ pan: Double, _ tilt: Double) -> Void
        var step: (_ by: Int) -> Void
    }
    @ObservationIgnored var calibration: CalibrationTarget? {
        didSet {
            driver.calibrating = calibration != nil
            if let calibration {
                driver.stickOverride = { pan, tilt in calibration.nudge(pan, tilt) }
            } else {
                driver.stickOverride = nil
            }
        }
    }

    func start(_ controller: ShowController) {
        driver.send = { [weak controller] action in controller?.perform(action) }
        driver.status = { [weak controller] in controller?.remoteStatus() ?? RemoteStatus() }
        driver.canMove = { [weak controller] in
            controller?.selectedFixtures.contains(where: \.profile.isMovingHead) ?? false
        }
        driver.onEvent = { [weak self, weak controller] event in
            guard let self, let controller else { return }
            switch event {
            case .aimAtMarker:
                guard self.calibration == nil, let m = controller.activeMarker else { return }
                controller.aimSelected(at: controller.markerPositions[m.id] ?? m.spatial.center)
            case .calibrationStep(let by):
                self.calibration?.step(by)
            case .action(let a):
                controller.perform(a)
            }
        }
        driver.start()
    }

    /// Mapping shown in the UI.
    static let help = GamepadMapper.help
        + " Calibrando: los sticks corrigen la cabeza actual; LB / RB: anterior / siguiente."
}
