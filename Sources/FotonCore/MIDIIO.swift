import CoreMIDI
import Foundation

/// Foton's MIDI out: a virtual source other apps can listen to ("Foton"), plus sending to hardware destinations.
public final class MIDIOutput: @unchecked Sendable {
    public static let shared = MIDIOutput()

    private var client = MIDIClientRef()
    private var source = MIDIEndpointRef()
    private var port = MIDIPortRef()
    private let lock = NSLock()

    private init() {
        MIDIClientCreateWithBlock("Foton salida" as CFString, &client, nil)
        MIDISourceCreateWithProtocol(client, "Foton" as CFString, ._1_0, &source)
        MIDIOutputPortCreate(client, "Foton salida" as CFString, &port)
    }

    /// Sends to apps listening to the "Foton" virtual source (MTC, MIDI clock).
    public func broadcast(_ bytes: [UInt8]) {
        withEventList(bytes) { MIDIReceivedEventList(source, $0) }
    }

    /// Sends to every hardware destination (controller LED feedback), or only those whose name contains `filter`.
    public func sendToDevices(_ bytes: [UInt8], filter: String? = nil) {
        for i in 0..<MIDIGetNumberOfDestinations() {
            let dest = MIDIGetDestination(i)
            if let filter, !filter.isEmpty {
                var name: Unmanaged<CFString>?
                MIDIObjectGetStringProperty(dest, kMIDIPropertyDisplayName, &name)
                guard ((name?.takeRetainedValue() as String?) ?? "").localizedCaseInsensitiveContains(filter) else { continue }
            }
            withEventList(bytes) { MIDISendEventList(port, dest, $0) }
        }
    }

    public static func destinationNames() -> [String] {
        (0..<MIDIGetNumberOfDestinations()).map { i in
            var name: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(MIDIGetDestination(i), kMIDIPropertyDisplayName, &name)
            return (name?.takeRetainedValue() as String?) ?? "Destino \(i + 1)"
        }
    }

    private func withEventList(_ bytes: [UInt8], _ body: (UnsafePointer<MIDIEventList>) -> Void) {
        let words = UMP.words(bytes)
        guard !words.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        words.withUnsafeBufferPointer { buf in
            _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, buf.count, buf.baseAddress!)
        }
        withUnsafePointer(to: &list) { body($0) }
    }
}

/// Listens to every MIDI source (MIDI 1.0 channel voice messages).
public final class MIDIInput: @unchecked Sendable {
    public var onEvent: (@MainActor (MIDIEvent) -> Void)?
    public var onSourcesChanged: (@MainActor ([String]) -> Void)?
    /// Incoming MIDI clock: tempo (once known) and whether this pulse starts a beat.
    public var onClock: (@MainActor (_ bpm: Double?, _ beat: Bool, _ running: Bool) -> Void)?
    private var follower = MIDIClockFollower()
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var enabled = false

    public init() {}

    public func setEnabled(_ on: Bool) {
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
