import AVFoundation
import CoreAudio
import Foundation
import FotonCore
import Observation

/// Sends the time engine out (ArtTimeCode, MTC, LTC) and the tempo as MIDI clock; can follow an incoming MIDI clock.
@MainActor @Observable
final class SyncService {
    var artTimecode = UserDefaults.standard.bool(forKey: "sync.artTimecode") {
        didSet { UserDefaults.standard.set(artTimecode, forKey: "sync.artTimecode") }
    }
    var mtcOut = UserDefaults.standard.bool(forKey: "sync.mtc") {
        didSet { UserDefaults.standard.set(mtcOut, forKey: "sync.mtc"); generator.mtc = mtcOut }
    }
    var midiClockOut = UserDefaults.standard.bool(forKey: "sync.clockOut") {
        didSet { UserDefaults.standard.set(midiClockOut, forKey: "sync.clockOut"); generator.clock = midiClockOut }
    }
    /// Show tempo follows an incoming MIDI clock (any source, when MIDI input is on).
    var midiClockIn = UserDefaults.standard.bool(forKey: "sync.clockIn") {
        didSet { UserDefaults.standard.set(midiClockIn, forKey: "sync.clockIn") }
    }
    var ltcOut = UserDefaults.standard.bool(forKey: "sync.ltc") {
        didSet { UserDefaults.standard.set(ltcOut, forKey: "sync.ltc"); restartLTC() }
    }
    /// Core Audio UID of the LTC output device (nil = system default).
    var ltcDevice = UserDefaults.standard.string(forKey: "sync.ltcDevice") {
        didSet { UserDefaults.standard.set(ltcDevice, forKey: "sync.ltcDevice"); restartLTC() }
    }
    var ltcLevel = UserDefaults.standard.object(forKey: "sync.ltcLevel") as? Double ?? 0.5 {
        didSet { UserDefaults.standard.set(ltcLevel, forKey: "sync.ltcLevel"); ltcBox.amplitude = Float(ltcLevel) }
    }

    private(set) var ltcError: String?
    /// Tempo of the incoming MIDI clock, if one is running.
    private(set) var incomingClockBPM: Double?

    @ObservationIgnored let timecode = TimecodeClock()
    @ObservationIgnored let beats = BeatClock()
    @ObservationIgnored private let generator = MIDISyncGenerator()
    @ObservationIgnored private let sender = UDPSender()
    @ObservationIgnored private var lastArtFrame: Int?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private let ltcBox = LTCBox()

    init() {
        generator.timecode = timecode
        generator.beats = beats
        generator.mtc = mtcOut
        generator.clock = midiClockOut
        generator.start()
        ltcBox.clock = timecode
        ltcBox.amplitude = Float(ltcLevel)
        restartLTC()
    }

    /// Called by the engine every tick.
    func update(ms: Int?, running: Bool, rate: TimecodeRate, beats b: Double, bpm: Double, output: OutputSettings) {
        timecode.update(ms: ms, running: running, rate: rate)
        beats.update(beats: b, bpm: bpm)
        guard artTimecode, let ms, let sender else {
            lastArtFrame = nil
            return
        }
        let tc = Timecode(ms: ms, rate: rate)
        let frame = tc.frameNumber(rate: rate)
        guard frame != lastArtFrame else { return }
        lastArtFrame = frame
        sender.bind(to: output.interface)
        let iface = output.interface.flatMap { name in NetworkInterface.list().first { $0.name == name } }
        let host = iface?.broadcast ?? (output.host.hasSuffix(".255") ? output.host : "255.255.255.255")
        sender.send(ArtTimeCode.packet(tc, rate: rate), host: host, port: 6454)
    }

    func clockIncoming(bpm: Double?) {
        incomingClockBPM = bpm
    }

    // MARK: LTC

    struct AudioDevice: Identifiable, Hashable {
        var uid: String
        var name: String
        var id: String { uid }
    }

    static func outputDevices() -> [AudioDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return nil }
            return AudioDevice(uid: string(id, kAudioDevicePropertyDeviceUID) ?? "", name: string(id, kAudioObjectPropertyName) ?? "Salida \(id)")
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

    private static func deviceID(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size)
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids)
        return ids.first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    private func restartLTC() {
        engine?.stop()
        engine = nil
        ltcError = nil
        guard ltcOut else { return }
        let engine = AVAudioEngine()
        if let uid = ltcDevice, let id = Self.deviceID(uid: uid) {
            do { try engine.outputNode.auAudioUnit.setDeviceID(id) } catch {
                ltcError = "No se pudo usar esa salida de audio: \(error.localizedDescription)"
            }
        }
        let sampleRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard sampleRate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
            ltcError = "La salida de audio no está disponible"
            return
        }
        ltcBox.reset(sampleRate: sampleRate)
        let box = ltcBox
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            guard let data = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            box.render(into: data, count: Int(frameCount))
            for extra in buffers.dropFirst() {
                extra.mData?.copyMemory(from: data, byteCount: Int(extra.mDataByteSize))
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
            self.engine = engine
        } catch {
            ltcError = "No se pudo arrancar el audio: \(error.localizedDescription)"
        }
    }
}

/// LTC encoder state used from the audio thread.
final class LTCBox: @unchecked Sendable {
    private let lock = NSLock()
    private var encoder = LTCEncoder(sampleRate: 48_000, rate: .fps25)
    weak var clock: TimecodeClock?
    var amplitude: Float = 0.5

    func reset(sampleRate: Double) {
        lock.lock()
        encoder = LTCEncoder(sampleRate: sampleRate, rate: clock?.rate ?? .fps25)
        lock.unlock()
    }

    func render(into out: UnsafeMutablePointer<Float>, count: Int) {
        lock.lock()
        defer { lock.unlock() }
        encoder.amplitude = amplitude
        let clock = clock
        if let rate = clock?.rate, encoder.rate != rate { encoder.rate = rate }
        encoder.render(into: out, count: count) {
            // LTC only runs while the position moves; a paused deck gives silence.
            guard let now = clock?.now(), now.running else { return nil }
            return Timecode(ms: Int(now.ms), rate: now.rate)
        }
    }
}

/// A high-priority thread that sends MTC quarter frames and MIDI clock pulses on time.
final class MIDISyncGenerator: @unchecked Sendable {
    var timecode: TimecodeClock?
    var beats: BeatClock?
    var mtc = false
    var clock = false

    private var thread: Thread?
    private var lastQuarter: Int?
    private var lastPulse: Int?
    private var clockRunning = false

    func start() {
        guard thread == nil else { return }
        let t = Thread { [weak self] in
            while let self {
                self.step()
                usleep(1000)
            }
        }
        t.qualityOfService = .userInteractive
        t.name = "Foton MIDI sync"
        thread = t
        t.start()
    }

    private func step() {
        let out = MIDIOutput.shared
        // MTC: four quarter frames per frame; a full frame after a jump or a restart.
        if mtc, let tc = timecode, let now = tc.now(), now.running {
            let quarter = Int(now.ms / 1000 * now.rate.framesPerSecond * 4)
            if tc.takeJump() || lastQuarter == nil || quarter < (lastQuarter ?? 0) || quarter - (lastQuarter ?? 0) > 8 {
                out.broadcast(MTC.fullFrame(Timecode(frame: quarter / 4, rate: now.rate), rate: now.rate))
                lastQuarter = quarter
            } else if let last = lastQuarter, quarter > last {
                for q in (last + 1)...quarter {
                    let piece = q % 8
                    let base = Timecode(frame: (q - piece) / 4, rate: now.rate)
                    out.broadcast(MTC.quarterFrame(piece, base, rate: now.rate))
                }
                lastQuarter = quarter
            }
        } else {
            lastQuarter = nil
        }
        // MIDI clock: 24 pulses per beat, Start when switched on, Stop when off.
        if clock, let b = beats?.beats() {
            let pulse = Int((b * 24).rounded(.down))
            if !clockRunning {
                out.broadcast([0xFA])
                clockRunning = true
                lastPulse = pulse
            } else if let last = lastPulse, pulse > last {
                for _ in 0..<min(pulse - last, 48) { out.broadcast([0xF8]) }
                lastPulse = pulse
            } else if let last = lastPulse, pulse < last - 24 {
                lastPulse = pulse
            }
        } else if clockRunning {
            out.broadcast([0xFC])
            clockRunning = false
            lastPulse = nil
        }
    }
}
