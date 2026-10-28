import CoreMIDI
import Foundation
import FotonCore

/// Foton's MIDI out: a virtual source other apps can listen to ("Foton"), plus sending to hardware destinations.
final class MIDIOutput: @unchecked Sendable {
    static let shared = MIDIOutput()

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
    func broadcast(_ bytes: [UInt8]) {
        withEventList(bytes) { MIDIReceivedEventList(source, $0) }
    }

    /// Sends to every hardware destination (controller LED feedback), or only those whose name contains `filter`.
    func sendToDevices(_ bytes: [UInt8], filter: String? = nil) {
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

    static func destinationNames() -> [String] {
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
