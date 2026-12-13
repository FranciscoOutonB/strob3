import CoreMIDI
import Foundation
import FotonCore
import Observation
#if canImport(Darwin)
import Darwin
#endif

/// OSC and MIDI control of the show, plus state feedback to OSC clients (Companion, TouchOSC…).
@MainActor @Observable
final class RemoteControl {
    @ObservationIgnored weak var controller: ShowController?

    // Settings (app-wide, not per show)
    var oscEnabled = UserDefaults.standard.bool(forKey: "oscEnabled") {
        didSet { UserDefaults.standard.set(oscEnabled, forKey: "oscEnabled"); restartOSC() }
    }
    var oscPort = UserDefaults.standard.object(forKey: "oscPort") as? Int ?? 8000 {
        didSet { UserDefaults.standard.set(oscPort, forKey: "oscPort"); restartOSC() }
    }
    var midiEnabled = UserDefaults.standard.bool(forKey: "midiEnabled") {
        didSet { UserDefaults.standard.set(midiEnabled, forKey: "midiEnabled"); midi.setEnabled(midiEnabled) }
    }
    var midiMap: MIDIMap = RemoteControl.loadMap() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(midiMap), forKey: "midiMap") }
    }

    /// While set, the next MIDI note/CC is assigned to this target.
    var learning: MIDITarget?
    /// Map mode (⌘⇧M): mappable controls show their assignment; click one, then move a control.
    var mapMode = false {
        didSet {
            if mapMode && !midiEnabled { midiEnabled = true }
            if !mapMode { learning = nil }
        }
    }

    func trigger(for target: MIDITarget) -> MIDITrigger? {
        midiMap.mappings.first { $0.target == target }?.trigger
    }
    private(set) var oscError: String?
    /// Which devices may control the show over OSC (approved on this Mac).
    var oscAccess = RemoteControl.loadAccess() {
        didSet {
            guard oscAccess != oldValue else { return }
            if let data = try? JSONEncoder().encode(oscAccess) { UserDefaults.standard.set(data, forKey: "oscAccess") }
            // Drop feedback to anyone no longer allowed.
            subscribers = subscribers.filter { oscAccess.allowed.contains(Self.ip($0.key)) || OSCAccess.isLocal(Self.ip($0.key)) || !oscAccess.requireApproval }
            clients = subscribers.keys.sorted()
        }
    }

    private static func loadAccess() -> OSCAccess {
        guard let data = UserDefaults.standard.data(forKey: "oscAccess"),
              let access = try? JSONDecoder().decode(OSCAccess.self, from: data) else { return OSCAccess() }
        return access
    }

    /// "192.168.1.20:9000" → "192.168.1.20"
    static func ip(_ endpoint: String) -> String {
        endpoint.split(separator: ":").dropLast().joined(separator: ":")
    }

    /// Most OSC clients that get feedback.
    static let maxSubscribers = 32
    private(set) var lastActivity: String?
    private(set) var clients: [String] = []
    private(set) var midiSources: [String] = []

    @ObservationIgnored private var osc: OSCServer?
    /// Bonjour ad so the iPad remote finds Foton without typing an address.
    @ObservationIgnored private var bonjour: NetService?
    static let bonjourType = "_foton-osc._udp."
    /// "STROB3 · MacBook de…" / "STROB3 Dev · …": the app name tells two instances on one Mac apart.
    /// The computer name comes from local config (no DNS lookup, unlike Host.current()).
    /// The computer's name usually carries its owner's ("MacBook de Ana"), so the ad uses a short random id
    /// instead; the operator can see it in Ajustes to tell two Macs apart.
    static var bonjourName: String {
        let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "STROB3"
        return "\(app) · \(bonjourID)"
    }

    static let bonjourID: String = {
        if let id = UserDefaults.standard.string(forKey: "bonjourID"), !id.isEmpty { return id }
        let id = String(UUID().uuidString.prefix(4))
        UserDefaults.standard.set(id, forKey: "bonjourID")
        return id
    }()
    /// Bands from the R3NE Bands plugin, filled on the OSC queue (see restartOSC).
    @ObservationIgnored nonisolated let oscBands = OSCBandsInput()
    @ObservationIgnored private let midi = MIDIInput()
    @ObservationIgnored private var subscribers: [String: (address: sockaddr_in, lastSeen: Date)] = [:]
    @ObservationIgnored private var lastStatus: RemoteStatus?
    @ObservationIgnored private var feedbackTimer: Timer?

    static let clientTimeout: TimeInterval = 60

    init() {
        midi.onEvent = { [weak self] event in self?.handle(event) }
        midi.onSourcesChanged = { [weak self] names in self?.midiSources = names }
        midi.onClock = { [weak self] bpm, beat, running in self?.controller?.midiClock(bpm: bpm, beat: beat, running: running) }
        feedbackTimer = Timer.commonModes(interval: 0.1) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sendFeedback()
                self?.sendMIDIFeedback()
            }
        }
    }

    func start() {
        restartOSC()
        midi.setEnabled(midiEnabled)
        web.controller = controller
        web.setEnabled(webEnabled, port: webPort, key: webKey)
    }

    // MARK: Web remote

    var webEnabled = UserDefaults.standard.bool(forKey: "webEnabled") {
        didSet { UserDefaults.standard.set(webEnabled, forKey: "webEnabled"); web.setEnabled(webEnabled, port: webPort, key: webKey) }
    }
    var webPort = UserDefaults.standard.object(forKey: "webPort") as? Int ?? 8080 {
        didSet { UserDefaults.standard.set(webPort, forKey: "webPort"); web.setEnabled(webEnabled, port: webPort, key: webKey) }
    }
    /// Secret in the control page's link: without it, nobody else on the venue's network can run the show.
    var webKey = UserDefaults.standard.string(forKey: "webKey").flatMap { $0.count >= 8 ? $0 : nil } ?? RemoteControl.newWebKey() {
        didSet { UserDefaults.standard.set(webKey, forKey: "webKey"); web.setEnabled(webEnabled, port: webPort, key: webKey) }
    }

    /// 10 characters from an alphabet without look-alikes (~50 bits): easy to read off the screen, hard to guess.
    static func newWebKey() -> String {
        let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")
        var generator = SystemRandomNumberGenerator()
        let key = String((0..<10).map { _ in alphabet.randomElement(using: &generator)! })
        UserDefaults.standard.set(key, forKey: "webKey")
        return key
    }
    @ObservationIgnored let web = WebRemote()

    // MARK: MIDI feedback

    @ObservationIgnored private var litState: [MIDITarget: Bool] = [:]

    /// Lights the controller's buttons to match Foton's state (only what changed).
    private func sendMIDIFeedback() {
        guard midiEnabled, midiMap.feedback, let controller else {
            litState = [:]
            return
        }
        for mapping in midiMap.mappings where mapping.trigger != nil && !mapping.target.isContinuous {
            let lit = controller.isLit(mapping.target)
            guard litState[mapping.target] != lit, let message = midiMap.feedbackMessage(for: mapping, lit: lit) else { continue }
            litState[mapping.target] = lit
            MIDIOutput.shared.sendToDevices(message, filter: midiFeedbackDevice)
        }
    }

    /// Only send feedback to destinations whose name contains this (empty = every device).
    var midiFeedbackDevice = UserDefaults.standard.string(forKey: "midiFeedbackDevice") ?? "" {
        didSet { UserDefaults.standard.set(midiFeedbackDevice, forKey: "midiFeedbackDevice"); litState = [:] }
    }

    func loadMIDIPreset(_ map: MIDIMap) {
        midiMap = map
        litState = [:]
    }

    private static func loadMap() -> MIDIMap {
        guard let data = UserDefaults.standard.data(forKey: "midiMap"),
              let map = try? JSONDecoder().decode(MIDIMap.self, from: data) else { return .standard }
        return map
    }

    // MARK: OSC

    private func restartOSC() {
        osc = nil
        bonjour?.stop()
        bonjour = nil
        subscribers = [:]
        clients = []
        oscError = nil
        guard oscEnabled else { return }
        do {
            let bands = oscBands
            osc = try OSCServer(port: UInt16(clamping: oscPort)) { [weak self] messages, sender in
                // R3NE Bands sends ~540 packets/s: store them here, off the main thread, and don't
                // count the plugin as a client (it never reads feedback).
                var rest: [OSCMessage] = []
                for m in messages {
                    if let slot = R3NEBandsOSC.slot(for: m.address), let v = m.arguments.first?.number {
                        bands.set(slot, Float(v))
                    } else {
                        rest.append(m)
                    }
                }
                guard !rest.isEmpty else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(rest, from: sender) } }
            }
            let service = NetService(domain: "", type: Self.bonjourType, name: Self.bonjourName, port: Int32(oscPort))
            service.publish()
            bonjour = service        } catch {
            oscError = "No se pudo abrir el puerto \(oscPort): \(error.localizedDescription)"
        }
    }

    private func received(_ messages: [OSCMessage], from sender: sockaddr_in) {
        let key = OSCServer.describe(sender)
        let ip = Self.ip(key)
        let before = oscAccess.pending
        switch oscAccess.decide(ip) {
        case .allow: break
        case .pending:
            if oscAccess.pending != before { lastActivity = "OSC: \(ip) pide permiso para controlar el show" }
            return
        case .deny: return
        }
        let isNew = subscribers[key] == nil
        guard !isNew || subscribers.count < Self.maxSubscribers else { return }
        subscribers[key] = (sender, Date())
        if isNew {
            clients = subscribers.keys.sorted()
            // A new client gets the whole state at once.
            if let status = controller?.remoteStatus() {
                for m in status.messages() { osc?.send(OSC.encode(m), to: sender) }
            }
        }
        for m in messages {
            lastActivity = "OSC \(m.address)"
            guard let action = OSC.action(for: m) else { continue }
            if action == .subscribe {
                if !isNew, let status = controller?.remoteStatus() {
                    for message in status.messages() { osc?.send(OSC.encode(message), to: sender) }
                }
                continue
            }
            if action == .ping {
                osc?.send(OSC.encode(OSCMessage("/foton/pong")), to: sender)
                continue
            }
            controller?.perform(action)
        }
    }

    private func sendFeedback() {
        guard let osc, let controller else { return }
        let cutoff = Date().addingTimeInterval(-Self.clientTimeout)
        let before = subscribers.count
        subscribers = subscribers.filter { $0.value.lastSeen > cutoff }
        if subscribers.count != before { clients = subscribers.keys.sorted() }
        guard !subscribers.isEmpty else { return }
        let status = controller.remoteStatus()
        let changes = status.changes(since: lastStatus)
        lastStatus = status
        for m in changes {
            let bytes = OSC.encode(m)
            for client in subscribers.values { osc.send(bytes, to: client.address) }
        }
    }

    // MARK: MIDI

    private func handle(_ event: MIDIEvent) {
        if let target = learning, event.kind != .noteOff {
            let trigger = MIDITrigger(event)
            midiMap.assign(target, to: trigger)
            learning = nil
            lastActivity = "MIDI aprendido: \(trigger.label) → \(target.label)"
            return
        }
        lastActivity = "MIDI \(event.kind == .controlChange ? "CC" : "nota") \(event.number) = \(event.value) (canal \(event.channel))"
        guard let action = midiMap.action(for: event) else { return }
        controller?.perform(action)
        litState = [:] // re-send lights: some controllers change a pad's LED when it's pressed
    }

    func resetMIDIMap() {
        midiMap = .standard
    }

    func clearTrigger(_ target: MIDITarget) {
        midiMap.clear(target)
    }
}

extension ShowController {
    /// Runs an action coming from OSC, MIDI or Companion.
    func perform(_ action: RemoteAction) {
        switch action {
        case .go(let list): go(list: listID(number: list))
        case .back(let list): back(list: listID(number: list))
        case .off(let list): off(list: listID(number: list))
        case .gotoCue(let number, let list):
            guard let id = listID(number: list), let index = self.list(id)?.index(ofNumber: number) else { return }
            fire(list: id, index: index)
        case .clear: clearProgrammer()
        case .tap: tap()
        case .setBPM(let bpm): setBPM(bpm)
        case .blackout(let on): blackout = on ?? !blackout
        case .highlight(let on): highlight = on ?? !highlight
        case .master(let level): grandMaster = level
        case .level(let list, let level):
            if let id = listID(number: list) { setLevel(of: id, level) }
        case .preset(let feature, let number):
            guard let group = FeatureGroup(number: feature) else { return }
            let pool = show.presets(for: group)
            if pool.indices.contains(number - 1) { applyPreset(pool[number - 1].id) }
        case .group(let n):
            let groups = show.groups
            if groups.indices.contains(n - 1) { selectGroup(groups[n - 1].id, additive: false) }
        case .command(let line): runCommand(line)
        case .flash(let list, let on):
            if let id = listID(number: list) { setFlash(id, on) }
        case .swap(let list, let on):
            if let id = listID(number: list) { setSwap(id, on) }
        case .strobe(let division): setStrobe(division)
        case .blinder(let on): liveFX.blinder = on ?? !liveFX.blinder
        case .chase(let division): setChase(division)
        case .pulse(let division): liveFX.pulse = division
        case .sparkle(let division): liveFX.sparkle = division
        case .kill(let on): liveFX.kill = on ?? !liveFX.kill
        case .colorFlash(let color): liveFX.colorFlash = color
        case .fxOff: fxOff()
        case .speed(let value): speedMaster = min(max(value, 0), 2)
        case .fixtureLevel(let number, let level):
            if let f = show.fixtures.first(where: { $0.number == number }) { setIntensity(of: f.id, level) }
        case .selectFixture(let number, let add):
            if let f = show.fixtures.first(where: { $0.number == number }) { remoteSelect(f.id, add: add) }
        case .selectNone: remoteSelectNone()
        case .param(let id, let value): setRemoteParam(id, value)
        case .nudge(let pan, let tilt): nudgeSelected(pan: pan, tilt: tilt)
        case .position(let pan, let tilt): positionSelected(pan: pan, tilt: tilt)
        case .color(let r, let g, let b, let useWhite): setSelectionColor(RGB(r, g, b), useWhite: useWhite)
        case .storePreset(let feature):
            if let group = FeatureGroup(number: feature) { _ = storePreset(group) }
        case .mirror(let pan, let tilt):
            mirrorPan = pan
            mirrorTilt = tilt
        case .subscribe, .ping: break
        }
    }

    /// Snapshot for OSC feedback.
    func remoteStatus() -> RemoteStatus {
        var s = RemoteStatus()
        let current = show
        s.show = showName
        s.timecode = timecode
        s.webPort = remote.webEnabled ? remote.webPort : 0
        s.webKey = remote.webEnabled ? remote.webKey : ""
        s.bpm = current.bpm
        s.master = grandMaster
        s.blackout = blackout
        s.highlight = highlight
        s.programmer = programmer.fixtureCount
        s.strobe = liveFX.strobe?.rawValue ?? 0
        s.chase = liveFX.chase?.rawValue ?? 0
        s.blinder = liveFX.blinder
        s.selectedList = (current.cueLists.firstIndex { $0.id == selectedList?.id } ?? 0) + 1
        s.executors = current.cueLists.map { list in
            let index = cueIndex(of: list.id)
            let cue = index.flatMap { list.cues.indices.contains($0) ? list.cues[$0] : nil }
            return RemoteStatus.Executor(name: list.name, cueNumber: cue?.numberText ?? "", cueName: cue?.name ?? "",
                                         level: level(of: list.id), active: index != nil, flash: flashing.contains(list.id))
        }
        s.speed = speedMaster
        let existing = Set(current.fixtures.map(\.id))
        let selected = selection
        s.groups = current.groups.map { g in
            let members = Set(g.fixtureIDs).intersection(existing)
            return RemoteStatus.Item(name: g.name, active: !members.isEmpty && members == selected)
        }
        let live = Dictionary(outputFixtures.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let held = programmer
        let selectedIDs = selection
        s.fixtures = current.fixtures.filter { $0.number > 0 }.sorted { $0.number < $1.number }.map { f in
            let out = live[f.id] ?? f
            return RemoteStatus.Fixture(number: f.number, name: f.name, level: (out.state[.intensity] * 100).rounded() / 100,
                                        programmed: held[f.id].values[.intensity] != nil,
                                        x: f.position.x, z: f.position.z, selected: selectedIDs.contains(f.id),
                                        color: Self.planColor(out))
        }
        let venue = current.venue
        s.venue = [venue.centerX, venue.centerZ, venue.width, venue.depth]
        let chosen = selectedFixtures
        s.selectionCount = chosen.count
        s.selectionTitle = chosen.count == 1 ? chosen[0].name : chosen.isEmpty ? "" : "\(chosen.count) luminarias"
        s.params = chosen.first.map(remoteParams) ?? []
        s.selectionColor = selectionColor.map { [min(max($0.r, 0), 1), min(max($0.g, 0), 1), min(max($0.b, 0), 1)] } ?? []
        s.mirrorPan = mirrorPan
        s.mirrorTilt = mirrorTilt
        // Same pad as the inspector: spans of the widest head, each dot on its own range.
        let heads = chosen.filter(\.profile.isMovingHead)
        if !heads.isEmpty {
            let mirrored = mirroredSelection
            s.panSpan = heads.map(\.profile.panRange).max() ?? 0
            s.tiltSpan = heads.map(\.profile.tiltRange).max() ?? 0
            s.heads = heads.prefix(RemoteStatus.maxHeads).map { f in
                let shown = programmedFixture(f.id) ?? f
                return RemoteStatus.Head(x: shown.state.pan / max(f.profile.panRange / 2, 0.001),
                                         y: shown.state.tilt / max(f.profile.tiltRange / 2, 0.001),
                                         mirrored: mirrored.contains(f.id))
            }
        }
        s.presets = FeatureGroup.allCases.map { feature in
            current.presets(for: feature).enumerated().map { i, p in
                RemoteStatus.Item(name: p.name, active: isLit(.preset(feature.number, i + 1)))
            }
        }
        return s
    }
}

// MARK: - iPad remote: selection controls

extension ShowController {
    /// Same order as the inspector's fader bank.
    static let remoteColorKinds: [ChannelKind] = [.red, .green, .blue, .white, .amber, .uv, .lime, .cyan, .magenta, .yellow]
    static let remoteBeamKinds: [ChannelKind] = [.zoom, .focus, .iris]

    /// Plan dot color: the beam color for RGB/CMY heads, warm white otherwise.
    static func planColor(_ f: Fixture) -> Int {
        guard f.mode.has(.red) || f.mode.has(.cyan) else { return 0xFFE6B3 }
        func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return byte(f.state[.red]) << 16 | byte(f.state[.green]) << 8 | byte(f.state[.blue])
    }

    /// The inspector's controls for the first selected fixture: dimmer, colors, beam, pan/tilt and raw channels.
    func remoteParams(for first: Fixture) -> [RemoteStatus.Param] {
        let shown = programmedFixture(first.id) ?? first
        let held = programmer[first.id]
        let mode = first.mode
        func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
        var params: [RemoteStatus.Param] = [
            RemoteStatus.Param(id: "k:intensity", label: "Dimmer", group: "Luz", value: shown.state[.intensity],
                               display: percent(shown.state[.intensity]), programmed: held.touches(.intensity),
                               kind: ChannelKind.intensity.rawValue),
        ]
        for kind in Self.remoteColorKinds where mode.has(kind) {
            params.append(RemoteStatus.Param(id: "k:\(kind.rawValue)", label: kind.label, group: "Color", value: shown.state[kind],
                                             display: percent(shown.state[kind]), programmed: held.touches(kind),
                                             kind: kind.rawValue))
        }
        for kind in Self.remoteBeamKinds where mode.has(kind) {
            params.append(RemoteStatus.Param(id: "k:\(kind.rawValue)", label: kind.label, group: "Haz", value: shown.state[kind],
                                             display: percent(shown.state[kind]), programmed: held.touches(kind),
                                             kind: kind.rawValue))
        }
        if first.profile.isMovingHead {
            for (id, range, degrees) in [("pan", first.profile.panRange, shown.state.pan), ("tilt", first.profile.tiltRange, shown.state.tilt)] {
                let span = max(range, 0.001)
                params.append(RemoteStatus.Param(id: id, label: id == "pan" ? "Pan" : "Tilt", group: "Posición",
                                                 value: min(max((degrees + span / 2) / span, 0), 1),
                                                 display: "\(Int(degrees.rounded()))°",
                                                 programmed: id == "pan" ? held.pan != nil : held.tilt != nil, kind: id))
            }
        }
        for channel in mode.channels where !channel.kind.isContinuous && channel.fineLevel == 0 {
            let dmx = shown.state.raw[channel.name] ?? channel.defaultValue
            let steps = StepPicker.steps(for: channel).map { r in
                RemoteStatus.Step(dmx: r.start, label: r.label, color: channel.kind == .colorWheel ? r.displayColor?.hex : nil)
            }
            let current = StepPicker.steps(for: channel).first { dmx >= $0.start && dmx <= $0.end }?.label
            params.append(RemoteStatus.Param(id: "raw:\(channel.name)", label: channel.name,
                                             group: steps.isEmpty ? "Canales" : channel.name,
                                             value: Double(dmx) / 255, display: current ?? "\(dmx)",
                                             programmed: held.raw[channel.name] != nil, steps: steps,
                                             kind: channel.kind.rawValue))
        }
        return params
    }

    /// Sets a selection control from the remote (same edits the inspector makes).
    func setRemoteParam(_ id: String, _ value: Double) {
        let v = min(max(value, 0), 1)
        if id.hasPrefix("k:"), let kind = ChannelKind(rawValue: String(id.dropFirst(2))) {
            program { p, _ in p.values[kind] = v }
        } else if id == "pan" || id == "tilt" {
            guard let first = selectedFixtures.first else { return }
            let span = max(id == "pan" ? first.profile.panRange : first.profile.tiltRange, 0.001)
            let degrees = v * span - span / 2
            let shown = Dictionary(selectedFixtures.compactMap { f in programmedFixture(f.id).map { (f.id, $0) } },
                                   uniquingKeysWith: { a, _ in a })
            program { p, f in
                // Freeze the other axis where it is so the head doesn't jump.
                if let s = shown[f.id] {
                    if p.pan == nil { p.pan = s.state.pan }
                    if p.tilt == nil { p.tilt = s.state.tilt }
                }
                p.follow = Follow.none
                if id == "pan" { p.pan = degrees } else { p.tilt = degrees }
            }
        } else if id.hasPrefix("raw:") {
            let name = String(id.dropFirst(4))
            program { p, _ in p.raw[name] = Int((v * 255).rounded()) }
        }
    }
}
