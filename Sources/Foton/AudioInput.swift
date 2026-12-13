import Accelerate
import AVFoundation
import CoreAudio
import FotonCore
import os

/// Listens to an audio input (interface, microphone, BlackHole…) and splits it into bands with an FFT.
/// Each band is normalized against its own recent peak, so it works at any volume.
@MainActor
final class AudioInput {
    private var engine: AVAudioEngine?
    private let analyzer = BandAnalyzer()
    private(set) var running = false
    private(set) var error: String?

    /// Latest bands (thread-safe snapshot of the audio thread's analysis).
    var bands: AudioBands { analyzer.read() }

    struct Device: Identifiable, Hashable {
        var uid: String
        var name: String
        var id: String { uid }
    }

    static func devices() -> [Device] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var s: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &s) == noErr, s > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            return Device(uid: uid, name: string(id, kAudioObjectPropertyName) ?? uid)
        }
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func deviceID(_ uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size)
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids)
        return ids.first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    func start(deviceUID: String?) {
        stop()
        error = nil
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if let deviceUID, let id = Self.deviceID(deviceUID) {
            do { try input.auAudioUnit.setDeviceID(id) } catch { self.error = "No se pudo usar esa entrada: \(error.localizedDescription)" }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            error = "La entrada no da audio (¿permiso de micrófono?)"
            return
        }
        analyzer.configure(sampleRate: format.sampleRate)
        let analyzer = analyzer
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            analyzer.process(buffer)
        }
        do {
            try engine.start()
            self.engine = engine
            running = true
        } catch {
            self.error = "No se pudo abrir la entrada de audio: \(error.localizedDescription)"
        }
    }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        running = false
        analyzer.clear()
    }
}
