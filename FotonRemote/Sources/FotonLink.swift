import FotonCore
import Foundation
import Network
import Observation

/// What the controls talk to. In remote mode: Foton on the Mac over OSC — finds it by Bonjour (or a typed
/// address), keeps it alive with /foton/ping and rebuilds Foton's state from the /foton/state feedback.
/// In show mode: the show running on this iPad (`ShowHost`), with the same actions and the same state.
/// Network I/O runs on its own queue; the UI never waits.
@MainActor @Observable
final class FotonLink {
    enum Phase: Equatable {
        /// No Foton found yet (or no address typed).
        case searching
        case connecting
        case connected
        /// Was connected, stopped answering: retrying.
        case lost
    }

    enum Mode: String, CaseIterable, Identifiable {
        /// Control remoto del Foton de la Mac.
        case remote
        /// El show corre en esta iPad.
        case show
        var id: String { rawValue }
        var title: String { self == .remote ? "Control remoto de la Mac" : "Show en esta iPad" }
    }

    static let serviceType = "_foton-osc._udp"

    /// A fresh install starts in «Show en esta iPad» with the demo show, so it works without a Mac on the network.
    var mode = Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .show {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: "mode")
            guard mode != oldValue else { return }
            status = RemoteStatus()
            localStatus = nil
            holds = [:]
            reconnect()
        }
    }
    /// The show on this iPad (show mode).
    @ObservationIgnored var local: ShowHost? {
        didSet {
            local?.onStatus = { [weak self] status in self?.applyLocal(status) }
        }
    }
    @ObservationIgnored private var localStatus: RemoteStatus?
    /// Xbox (or any extended) gamepad: same buttons as Foton on the Mac, to the Mac or to the show here.
    let gamepad = GamepadDriver()

    private(set) var status = RemoteStatus()
    private(set) var phase: Phase = .searching
    /// Bonjour names of the Fotons on the network.
    private(set) var found: [String] = []
    /// What we're talking to (service name or host:port).
    private(set) var peer = ""

    // Settings, kept between launches.
    var useManual = UserDefaults.standard.bool(forKey: "useManual") {
        didSet { UserDefaults.standard.set(useManual, forKey: "useManual"); reconnect() }
    }
    var manualHost = UserDefaults.standard.string(forKey: "manualHost") ?? "" {
        didSet { UserDefaults.standard.set(manualHost, forKey: "manualHost") }
    }
    var manualPort = UserDefaults.standard.object(forKey: "manualPort") as? Int ?? 8000 {
        didSet { UserDefaults.standard.set(manualPort, forKey: "manualPort") }
    }
    /// Bonjour name to use; nil = the first Foton found.
    var preferredService = UserDefaults.standard.string(forKey: "preferredService") {
        didSet { UserDefaults.standard.set(preferredService, forKey: "preferredService"); reconnect() }
    }

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var connection: NWConnection?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastHeard = Date.distantPast
    @ObservationIgnored private var attemptedAt = Date.distantPast
    @ObservationIgnored private let queue = DispatchQueue(label: "foton.remote.link")
    /// Feedback addresses of faders under a finger: Foton's echo is ignored until shortly after release.
    @ObservationIgnored private var holds: [String: Date] = [:]

    /// Seconds without hearing from Foton before we call it lost and reconnect.
    static let timeout: TimeInterval = 3

    func start() {
        guard timer == nil else { return }
        startGamepad()
        startMIDI()
        startBrowser()
        reconnect()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common) // keeps ticking while a fader is being dragged
        timer = t
    }

    private func startGamepad() {
        gamepad.status = { [weak self] in self?.status ?? RemoteStatus() }
        gamepad.send = { [weak self] action in self?.route(action) }
        gamepad.canMove = { [weak self] in (self?.status.selectionCount ?? 0) > 0 }
        gamepad.start()
    }

    /// Gamepad and MIDI: faders they move follow at once on screen, like dragging them.
    func route(_ action: RemoteAction) {
        switch action {
        case .master(let v): setMaster(v)
        case .speed(let v): setSpeed(v)
        case .level(let n, let v): setLevel(exec: n, v)
        default: send(action)
        }
    }

    // MARK: MIDI (USB or Bluetooth controllers, network MIDI)

    var midiEnabled = UserDefaults.standard.bool(forKey: "midiEnabled") {
        didSet { UserDefaults.standard.set(midiEnabled, forKey: "midiEnabled"); midi.setEnabled(midiEnabled); litState = [:] }
    }
    var midiMap: MIDIMap = FotonLink.loadMIDIMap() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(midiMap), forKey: "midiMap"); litState = [:] }
    }
    /// While set, the next note or CC is assigned to this target.
    var learning: MIDITarget?
    private(set) var midiSources: [String] = []
    private(set) var lastMIDI: String?
    @ObservationIgnored private let midi = MIDIInput()
    @ObservationIgnored private var litState: [MIDITarget: Bool] = [:]
    @ObservationIgnored private var feedbackTimer: Timer?

    private func startMIDI() {
        midi.onEvent = { [weak self] event in self?.handle(event) }
        midi.onSourcesChanged = { [weak self] names in self?.midiSources = names }
        midi.setEnabled(midiEnabled)
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendMIDIFeedback() }
        }
        RunLoop.main.add(t, forMode: .common)
        feedbackTimer = t
    }

    private func handle(_ event: MIDIEvent) {
        if let target = learning, event.kind != .noteOff {
            let trigger = MIDITrigger(event)
            midiMap.assign(target, to: trigger)
            midiMap.name = "Personalizado"
            learning = nil
            lastMIDI = "Aprendido: \(trigger.label) → \(target.label)"
            return
        }
        lastMIDI = "\(event.kind == .controlChange ? "CC" : "Nota") \(event.number) = \(event.value) · canal \(event.channel)"
        guard let action = midiMap.action(for: event) else { return }
        route(action)
        litState = [:] // some controllers change a pad's LED when pressed: send the lights again
    }

    /// Lights the controller's buttons to match the console (only what changed).
    private func sendMIDIFeedback() {
        guard midiEnabled, midiMap.feedback else { return }
        let s = status
        for mapping in midiMap.mappings where mapping.trigger != nil && !mapping.target.isContinuous {
            let lit = s.isLit(mapping.target)
            guard litState[mapping.target] != lit, let message = midiMap.feedbackMessage(for: mapping, lit: lit) else { continue }
            litState[mapping.target] = lit
            MIDIOutput.shared.sendToDevices(message)
        }
    }

    private static func loadMIDIMap() -> MIDIMap {
        guard let data = UserDefaults.standard.data(forKey: "midiMap"),
              let map = try? JSONDecoder().decode(MIDIMap.self, from: data) else { return .standard }
        return map
    }

    // MARK: Sending

    func send(_ action: RemoteAction) {
        if mode == .show {
            local?.perform(action)
            return
        }
        guard let connection else { return }
        connection.send(content: Data(OSC.encode(action.oscMessage)), completion: .idempotent)
    }

    /// Master, speed and executor faders: follows the finger locally and holds off Foton's echo.
    func setMaster(_ v: Double) {
        hold("/foton/state/master")
        status.master = v
        send(.master(v))
    }

    func setSpeed(_ v: Double) {
        hold("/foton/state/speed")
        status.speed = v
        send(.speed(v))
    }

    func setLevel(exec n: Int, _ v: Double) {
        hold("/foton/state/exec/\(n)/level")
        if status.executors.indices.contains(n - 1) { status.executors[n - 1].level = v }
        send(.level(list: n, v))
    }

    /// Fixture faders are fed back by list position, not number: hold the slot that has this number.
    func setFixtureLevel(number: Int, _ v: Double) {
        if let i = status.fixtures.firstIndex(where: { $0.number == number }) {
            hold("/foton/state/fixture/\(i + 1)/level")
            status.fixtures[i].level = v
            status.fixtures[i].programmed = true
        }
        send(.fixtureLevel(number: number, v))
    }

    /// A selection control (pan, color, gobo…). Feedback is by position in the param list.
    func setParam(_ id: String, _ v: Double) {
        if let i = status.params.firstIndex(where: { $0.id == id }) {
            hold("/foton/state/sel/param/\(i + 1)/value")
            status.params[i].value = v
            status.params[i].programmed = true
        }
        send(.param(id, v))
    }

    func releaseParam(_ id: String) {
        if let i = status.params.firstIndex(where: { $0.id == id }) { release("/foton/state/sel/param/\(i + 1)/value") }
    }

    /// Selection color from the color tab: follows the finger and holds off Foton's echo.
    func setColor(_ c: RGB, useWhite: Bool) {
        hold("/foton/state/sel/color")
        status.selectionColor = [c.r, c.g, c.b].map { min(max($0, 0), 1) }
        send(.color(r: c.r, g: c.g, b: c.b, useWhite: useWhite))
    }

    func releaseColor() {
        release("/foton/state/sel/color")
    }

    /// Optimistic selection so the plan answers the touch at once; Foton's feedback confirms it.
    func select(number: Int, add: Bool) {
        for i in status.fixtures.indices {
            if status.fixtures[i].number == number {
                status.fixtures[i].selected = add ? !status.fixtures[i].selected : true
            } else if !add {
                status.fixtures[i].selected = false
            }
        }
        send(.selectFixture(number: number, add: add))
    }

    func selectNone() {
        for i in status.fixtures.indices { status.fixtures[i].selected = false }
        send(.selectNone)
    }

    func releaseFixture(number: Int) {
        if let i = status.fixtures.firstIndex(where: { $0.number == number }) { release("/foton/state/fixture/\(i + 1)/level") }
    }

    /// Call when the finger leaves a fader.
    func release(_ address: String) {
        holds[address] = Date().addingTimeInterval(0.6)
    }

    private func hold(_ address: String) {
        holds[address] = .distantFuture
    }

    // MARK: Connection

    func reconnect() {
        connection?.cancel()
        connection = nil
        attemptedAt = Date()
        if mode == .show {
            phase = .connected
            peer = "Show en esta iPad"
            return
        }
        guard let (endpoint, name) = endpoint() else {
            phase = .searching
            peer = ""
            return
        }
        peer = name
        if phase != .lost { phase = .connecting }
        let params = NWParameters.udp
        // Foton's OSC server is IPv4: don't let Bonjour hand us an IPv6 address.
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let c = NWConnection(to: endpoint, using: params)
        connection = c
        c.stateUpdateHandler = { [weak self] state in
            guard case .ready = state else { return }
            Task { @MainActor in
                guard let self, self.connection === c else { return }
                self.send(.ping) // a new client gets the whole state from Foton
            }
        }
        Self.listen(c) { [weak self] messages in
            Task { @MainActor in self?.received(messages, on: c) }
        }
        c.start(queue: queue)
    }

    private func endpoint() -> (NWEndpoint, String)? {
        if useManual {
            let host = manualHost.trimmingCharacters(in: .whitespaces)
            guard !host.isEmpty, let port = NWEndpoint.Port(rawValue: UInt16(clamping: manualPort)) else { return nil }
            return (.hostPort(host: NWEndpoint.Host(host), port: port), "\(host):\(manualPort)")
        }
        let name = preferredService ?? found.first
        guard let name, found.contains(name) else { return nil }
        return (.service(name: name, type: Self.serviceType, domain: "local.", interface: nil), name)
    }

    private nonisolated static func listen(_ c: NWConnection, _ deliver: @escaping @Sendable ([OSCMessage]) -> Void) {
        c.receiveMessage { data, _, _, error in
            if let data, !data.isEmpty {
                let messages = OSC.parse([UInt8](data))
                if !messages.isEmpty { deliver(messages) }
            }
            if error == nil { listen(c, deliver) }
        }
    }

    private func received(_ messages: [OSCMessage], on c: NWConnection) {
        guard c === connection else { return }
        lastHeard = Date()
        if phase != .connected {
            // Back after a gap on the same connection: changes sent meanwhile were lost, ask for everything.
            if phase == .lost { send(.subscribe) }
            phase = .connected
        }
        let now = Date()
        var s = status
        for m in messages {
            if let until = holds[m.address], until > now { continue }
            s.apply(m)
        }
        if s != status { status = s }
    }

    /// Show mode: the runner's state, as changes, through the same path as Foton's feedback
    /// (so a fader under a finger isn't pulled back by its own echo).
    private func applyLocal(_ new: RemoteStatus) {
        guard mode == .show else { return }
        let messages = new.changes(since: localStatus)
        localStatus = new
        guard !messages.isEmpty else { return }
        let now = Date()
        var s = status
        for m in messages {
            if let until = holds[m.address], until > now { continue }
            s.apply(m)
        }
        if s != status { status = s }
    }

    /// Copying the Mac's show to this iPad.
    private(set) var copyingShow = false
    /// Name of the last show copied from the Mac (offers to run it here).
    private(set) var copiedShow: String?

    /// Downloads the show open in the Mac we're controlling (whole file: patch, cues, phasers, patterns)
    /// and opens it in the iPad's show, without switching modes: the Mac keeps running the lights.
    func copyShowFromMac() async {
        guard let local, let host = macHost, !copyingShow else { return }
        copyingShow = true
        defer { copyingShow = false }
        // Foton tells its web port in the feedback; older versions don't, so try the default.
        let port = status.webPort > 0 ? status.webPort : 8080
        let address = host.contains(":") && !host.contains(".") ? "[\(host)]:\(port)" : "\(host):\(port)"
        copiedShow = nil
        await local.receive(from: address, key: status.webKey)
        if local.message?.hasPrefix("Recibido") == true { copiedShow = local.showName }
    }

    /// Address of the Mac we're connected to in remote mode (to receive its show).
    var macHost: String? {
        if useManual, !manualHost.isEmpty { return manualHost }
        guard case .hostPort(let host, _)? = connection?.currentPath?.remoteEndpoint else { return nil }
        switch host {
        case .ipv4(let a): return "\(a)"
        case .name(let n, _): return n
        default: return "\(host)"
        }
    }

    private func tick() {
        if mode == .show { return }
        send(.ping)
        let silent = Date().timeIntervalSince(lastHeard) > Self.timeout
        if phase == .connected, silent {
            phase = .lost
            reconnect()
        } else if phase != .connected, Date().timeIntervalSince(attemptedAt) > Self.timeout {
            reconnect()
        }
    }

    // MARK: Bonjour

    private func startBrowser() {
        let b = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: NWParameters())
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { r -> String? in
                if case .service(let name, _, _, _) = r.endpoint { return name }
                return nil
            }.sorted()
            Task { @MainActor in self?.foundChanged(names) }
        }
        b.start(queue: queue)
        browser = b
    }

    private func foundChanged(_ names: [String]) {
        let before = found
        found = names
        // A Foton just appeared and we had nothing to talk to: connect now instead of on the next tick.
        if !useManual, phase == .searching || (phase != .connected && before != names) { reconnect() }
    }
}
