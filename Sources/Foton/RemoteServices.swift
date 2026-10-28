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
    private(set) var oscError: String?
    private(set) var lastActivity: String?
    private(set) var clients: [String] = []
    private(set) var midiSources: [String] = []

    @ObservationIgnored private var osc: OSCServer?
    @ObservationIgnored private let midi = MIDIInput()
    @ObservationIgnored private var subscribers: [String: (address: sockaddr_in, lastSeen: Date)] = [:]
    @ObservationIgnored private var lastStatus: RemoteStatus?
    @ObservationIgnored private var feedbackTimer: Timer?

    static let clientTimeout: TimeInterval = 60

    init() {
        midi.onEvent = { [weak self] event in self?.handle(event) }
        midi.onSourcesChanged = { [weak self] names in self?.midiSources = names }
        midi.onClock = { [weak self] bpm, beat, running in self?.controller?.midiClock(bpm: bpm, beat: beat, running: running) }
        feedbackTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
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
        web.setEnabled(webEnabled, port: webPort)
    }

    // MARK: Web remote

    var webEnabled = UserDefaults.standard.bool(forKey: "webEnabled") {
        didSet { UserDefaults.standard.set(webEnabled, forKey: "webEnabled"); web.setEnabled(webEnabled, port: webPort) }
    }
    var webPort = UserDefaults.standard.object(forKey: "webPort") as? Int ?? 8080 {
        didSet { UserDefaults.standard.set(webPort, forKey: "webPort"); web.setEnabled(webEnabled, port: webPort) }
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
        subscribers = [:]
        clients = []
        oscError = nil
        guard oscEnabled else { return }
        do {
            osc = try OSCServer(port: UInt16(clamping: oscPort)) { [weak self] messages, sender in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(messages, from: sender) } }
            }
        } catch {
            oscError = "No se pudo abrir el puerto \(oscPort): \(error.localizedDescription)"
        }
    }

    private func received(_ messages: [OSCMessage], from sender: sockaddr_in) {
        let key = OSCServer.describe(sender)
        let isNew = subscribers[key] == nil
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
            let trigger = MIDITrigger(event.kind == .controlChange ? .controller : .note, channel: event.channel, number: event.number)
            var map = midiMap
            // One control per target, and a control drives only one target.
            for i in map.mappings.indices where map.mappings[i].trigger == trigger { map.mappings[i].trigger = nil }
            if let i = map.mappings.firstIndex(where: { $0.target == target }) {
                map.mappings[i].trigger = trigger
            } else {
                map.mappings.append(MIDIMapping(target, trigger))
            }
            midiMap = map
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
        guard let i = midiMap.mappings.firstIndex(where: { $0.target == target }) else { return }
        midiMap.mappings[i].trigger = nil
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
        case .fxOff: fxOff()
        case .subscribe: break
        }
    }

    /// Snapshot for OSC feedback.
    func remoteStatus() -> RemoteStatus {
        var s = RemoteStatus()
        let current = show
        s.show = showName
        s.timecode = timecode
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
                                         level: level(of: list.id), active: index != nil)
        }
        return s
    }
}

/// Listens to every MIDI source (MIDI 1.0 channel voice messages).
final class MIDIInput: @unchecked Sendable {
    var onEvent: (@MainActor (MIDIEvent) -> Void)?
    var onSourcesChanged: (@MainActor ([String]) -> Void)?
    /// Incoming MIDI clock: tempo (once known) and whether this pulse starts a beat.
    var onClock: (@MainActor (_ bpm: Double?, _ beat: Bool, _ running: Bool) -> Void)?
    private var follower = MIDIClockFollower()
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var enabled = false

    func setEnabled(_ on: Bool) {
        enabled = on
        if on { setUp() }
        connectSources()
    }

    private func setUp() {
        guard client == 0 else { return }
        MIDIClientCreateWithBlock("Foton" as CFString, &client) { [weak self] notification in
            if notification.pointee.messageID == .msgSetupChanged {
                DispatchQueue.main.async { self?.connectSources() }
            }
        }
        MIDIInputPortCreateWithProtocol(client, "Foton entrada" as CFString, ._1_0, &port) { [weak self] list, _ in
            self?.read(list)
        }
    }

    private func connectSources() {
        var names: [String] = []
        for i in 0..<MIDIGetNumberOfSources() {
            let source = MIDIGetSource(i)
            var name: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &name)
            names.append((name?.takeRetainedValue() as String?) ?? "Fuente \(i + 1)")
            guard port != 0 else { continue }
            if enabled { MIDIPortConnectSource(port, source, nil) } else { MIDIPortDisconnectSource(port, source) }
        }
        let callback = onSourcesChanged
        DispatchQueue.main.async { MainActor.assumeIsolated { callback?(names) } }
    }

    private func read(_ list: UnsafePointer<MIDIEventList>) {
        var events: [MIDIEvent] = []
        var clock: (bpm: Double?, beat: Bool, running: Bool)?
        for packet in list.unsafeSequence() {
            let words = packet.words()
            for word in words {
                // Type 1 = system real-time: clock pulses, start, continue, stop.
                if word >> 28 == 0x1 {
                    let now = ProcessInfo.processInfo.systemUptime
                    switch UInt8((word >> 16) & 0xFF) {
                    case 0xF8:
                        let bpm = follower.pulse(at: now)
                        let beat = follower.isOnBeat
                        if beat || clock == nil { clock = (bpm, beat, true) }
                    case 0xFA, 0xFB:
                        follower.start()
                        clock = (nil, false, true)
                    case 0xFC:
                        follower.stop()
                        clock = (nil, false, false)
                    default: break
                    }
                    continue
                }
                // Universal MIDI Packet type 2 = MIDI 1.0 channel voice: [type|group][status][data1][data2]
                guard word >> 28 == 0x2 else { continue }
                let status = UInt8((word >> 16) & 0xFF), d1 = UInt8((word >> 8) & 0x7F), d2 = UInt8(word & 0x7F)
                if let e = MIDIEvent(status: status, data1: d1, data2: d2) { events.append(e) }
            }
        }
        if let clock, enabled {
            let callback = onClock
            DispatchQueue.main.async { MainActor.assumeIsolated { callback?(clock.bpm, clock.beat, clock.running) } }
        }
        guard !events.isEmpty, enabled else { return }
        let callback = onEvent
        DispatchQueue.main.async { MainActor.assumeIsolated { for e in events { callback?(e) } } }
    }
}
