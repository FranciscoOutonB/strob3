import Foundation
import GameController
import Observation

/// Reads an Xbox (or any extended) gamepad and turns it into console actions through `GamepadMapper`.
/// Shared by Foton on the Mac and the iPad app; each one says where the actions go.
///
/// The system only delivers gamepad input to the app in front.
@MainActor @Observable
public final class GamepadDriver {
    /// Name of the connected gamepad, nil when none.
    public private(set) var connected: String?
    /// A trigger is squeezed: fine mode.
    public private(set) var fineActive = false
    /// ⧉ held: the shift layer.
    public private(set) var shiftActive = false
    /// Executor the buttons act on (1-based).
    public private(set) var executor = 1

    /// Where the actions go (OSC to the Mac, the local show, the Mac's controller).
    @ObservationIgnored public var send: (RemoteAction) -> Void = { _ in }
    /// The console's current state (executors, master, speed, strobe, groups), read on each press.
    @ObservationIgnored public var status: () -> RemoteStatus = { RemoteStatus() }
    /// Events only the app handles (aim at the marker, calibration steps).
    @ObservationIgnored public var onEvent: (GamepadEvent) -> Void = { _ in }
    /// When set, the sticks go here (degrees per frame) instead of moving the selection.
    @ObservationIgnored public var stickOverride: ((_ pan: Double, _ tilt: Double) -> Void)?
    /// Degrees per second at full deflection for `stickOverride` (calibration is slow and precise).
    @ObservationIgnored public var overrideRate = 10.0
    /// Whether moving the sticks should nudge the selection now (e.g. only when heads are selected).
    @ObservationIgnored public var canMove: () -> Bool = { true }

    public var calibrating: Bool {
        get { mapper.calibrating }
        set { mapper.calibrating = newValue }
    }

    @ObservationIgnored private var mapper = GamepadMapper()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastTick: Date?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var bound: Set<ObjectIdentifier> = []

    public init() {}

    public func start() {
        guard timer == nil else { return }
        let center = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect, .GCControllerDidBecomeCurrent] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        GCController.startWirelessControllerDiscovery {}
        refresh()
        // Sticks are polled at 60 Hz on the main thread; the DMX output runs on its own thread and never waits for this.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        GCController.stopWirelessControllerDiscovery()
        release()
    }

    private var pad: GCExtendedGamepad? {
        (GCController.current?.extendedGamepad) ?? GCController.controllers().lazy.compactMap(\.extendedGamepad).first
    }

    private func refresh() {
        let c = GCController.current.flatMap { $0.extendedGamepad == nil ? nil : $0 }
            ?? GCController.controllers().first { $0.extendedGamepad != nil }
        let name = c.map { $0.vendorName ?? "Control" }
        if connected != name {
            if name == nil { release() }
            connected = name
        }
        let live = Set(GCController.controllers().map(ObjectIdentifier.init))
        bound.formIntersection(live)
        for c in GCController.controllers() where !bound.contains(ObjectIdentifier(c)) {
            if bind(c) { bound.insert(ObjectIdentifier(c)) }
        }
    }

    private func bind(_ c: GCController) -> Bool {
        guard let pad = c.extendedGamepad else { return false }
        let buttons: [(GCControllerButtonInput?, GamepadButton)] = [
            (pad.buttonA, .a), (pad.buttonB, .b), (pad.buttonX, .x), (pad.buttonY, .y),
            (pad.leftShoulder, .leftShoulder), (pad.rightShoulder, .rightShoulder),
            (pad.dpad.up, .dpadUp), (pad.dpad.down, .dpadDown), (pad.dpad.left, .dpadLeft), (pad.dpad.right, .dpadRight),
            (pad.buttonMenu, .menu), (pad.buttonOptions, .view),
            (pad.leftThumbstickButton, .leftStick), (pad.rightThumbstickButton, .rightStick),
        ]
        for (input, button) in buttons {
            input?.pressedChangedHandler = { [weak self] _, _, pressed in
                MainActor.assumeIsolated { self?.handle(button, pressed: pressed) }
            }
        }
        return true
    }

    /// Also callable by tests or on-screen buttons.
    public func handle(_ button: GamepadButton, pressed: Bool) {
        let events = mapper.button(button, pressed: pressed, status: status())
        sync()
        deliver(events)
    }

    private func release() {
        deliver(mapper.releaseAll())
        sync()
    }

    private func deliver(_ events: [GamepadEvent]) {
        for e in events {
            if case .action(let a) = e { send(a) } else { onEvent(e) }
        }
    }

    private func sync() {
        if executor != mapper.executor { executor = mapper.executor }
        if shiftActive != mapper.shift { shiftActive = mapper.shift }
    }

    private func tick() {
        let now = Date()
        let dt = lastTick.map { now.timeIntervalSince($0) } ?? 0
        lastTick = now
        guard let pad else { return }
        let left = (x: Double(pad.leftThumbstick.xAxis.value), y: Double(pad.leftThumbstick.yAxis.value))
        let right = (x: Double(pad.rightThumbstick.xAxis.value), y: Double(pad.rightThumbstick.yAxis.value))
        let trigger = Double(max(pad.leftTrigger.value, pad.rightTrigger.value))
        let fine = GamepadMath.fineScale(trigger: trigger) < 1
        if fine != fineActive { fineActive = fine }

        if let stickOverride {
            let d = GamepadMapper.sticks(left: left, right: right, trigger: trigger, dt: dt,
                                         panRate: overrideRate, tiltRate: overrideRate)
            if d.pan != 0 || d.tilt != 0 { stickOverride(d.pan, d.tilt) }
            return
        }
        let d = GamepadMapper.sticks(left: left, right: right, trigger: trigger, dt: dt)
        guard d.pan != 0 || d.tilt != 0, canMove() else { return }
        send(.nudge(pan: d.pan, tilt: d.tilt))
    }
}
