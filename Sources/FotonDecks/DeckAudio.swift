import AVFoundation
import CoreAudio
import FotonCore
import os

/// Plays one deck's audio from memory at any speed, forwards or backwards. The deck's timeline (in `DeckRig`)
/// is the reference: the audio follows it, corrects drift smoothly, and chases the hand while scratching.
@MainActor
final class DeckAudio {
    /// Each deck has its own engine so it can go to its own output (e.g. a channel of an audio interface).
    private let engine = AVAudioEngine()
    /// Master Tempo: speed changes, key stays.
    private let keylock = AVAudioUnitTimePitch()
    /// Mixer channel: low / mid / high EQ and the colour filter (low-pass or high-pass).
    private let eq = AVAudioUnitEQ(numberOfBands: 5)
    private let meter = Meter()
    private var trim: Float = 1
    private let voice = Voice()
    private var source: AVAudioSourceNode?
    private var volumeSetting: Float = 1
    private(set) var lengthMs: Int?
    private var masterTempo = false
    private var keyShiftCents = 0
    private var scratching = false

    init(outputUID: String?) {
        if let outputUID { Self.select(outputUID, on: engine) }
        engine.attach(keylock)
        engine.attach(eq)
        let bands = eq.bands
        bands[0].filterType = .lowShelf
        bands[0].frequency = 90
        bands[1].filterType = .parametric
        bands[1].frequency = 1_000
        bands[1].bandwidth = 1.6
        bands[2].filterType = .highShelf
        bands[2].frequency = 9_000
        bands[3].filterType = .lowPass
        bands[3].frequency = 20_000
        bands[4].filterType = .highPass
        bands[4].frequency = 20
        for band in bands { band.bypass = true; band.gain = 0 }
        bands[3].bypass = true
        bands[4].bypass = true
        connectChain()
    }

    private func connectChain() {
        engine.connect(keylock, to: eq, format: nil)
        engine.connect(eq, to: engine.mainMixerNode, format: nil)
        eq.removeTap(onBus: 0)
        let meter = meter
        eq.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            guard let data = buffer.floatChannelData else { return }
            var peak: Float = 0
            for c in 0..<Int(buffer.format.channelCount) {
                for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(data[c][i])) }
            }
            meter.set(peak)
        }
    }

    /// Peak level after EQ and fader (0…1+), for the channel meter.
    var level: Float { meter.read() }

    /// EQ gains in dB (−26 = kill … +6), like a DJM channel. It's an isolator: the knob at the bottom removes the band.
    func setEQ(low: Double, mid: Double, high: Double) {
        func gain(_ db: Double) -> Float { db <= -25.5 ? 0 : Float(pow(10, db / 20)) }
        voice.setEQ(low: gain(low), mid: gain(mid), high: gain(high))
    }

    /// Colour filter: −1 … 0 low-pass down to 150 Hz, 0 off, 0 … 1 high-pass up to 6 kHz.
    func setFilter(_ value: Double) {
        let bands = eq.bands
        let v = min(max(value, -1), 1)
        bands[3].bypass = v > -0.02
        bands[4].bypass = v < 0.02
        if v < 0 { bands[3].frequency = Float(20_000 * pow(150.0 / 20_000, -v)) }
        if v > 0 { bands[4].frequency = Float(20 * pow(6_000.0 / 20, v)) }
    }

    /// Trim in dB (−∞…+9).
    func setTrim(_ db: Double) {
        trim = Float(pow(10, db / 20))
        source?.volume = volumeSetting * trim
    }

    /// Master output level 0…1.
    func setMaster(_ value: Double) {
        engine.mainMixerNode.outputVolume = Float(value)
    }

    var isLoaded: Bool { lengthMs != nil }

    func detach() {
        engine.stop()
    }

    var volume: Float {
        get { volumeSetting }
        set {
            volumeSetting = newValue
            source?.volume = newValue * trim
        }
    }

    /// Switches this deck to another output device (nil = system default).
    func setOutput(_ uid: String?) {
        let running = engine.isRunning
        engine.stop()
        Self.select(uid ?? Self.defaultOutputUID() ?? "", on: engine)
        connectChain()
        if running { try? engine.start() }
    }

    /// Decodes the whole file into memory (16-bit), off the main thread.
    func load(_ url: URL?) async throws {
        voice.install(samples: [], channels: 2, sampleRate: 44_100)
        lengthMs = nil
        guard let url else { return }
        let decoded = try await Task.detached { try Self.decode(url) }.value
        voice.install(samples: decoded.samples, channels: 2, sampleRate: decoded.sampleRate)
        lengthMs = Int(Double(decoded.samples.count / 2) / decoded.sampleRate * 1000)
        if let source { engine.detach(source) }
        let format = AVAudioFormat(standardFormatWithSampleRate: decoded.sampleRate, channels: 2)!
        let voice = voice
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, bufferList -> OSStatus in
            voice.render(UnsafeMutableAudioBufferListPointer(bufferList), count: Int(frameCount))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: keylock, format: format)
        node.volume = volumeSetting * trim
        source = node
        if !engine.isRunning { try? engine.start() }
    }

    nonisolated private static func decode(_ url: URL) throws -> (samples: [Int16], sampleRate: Double) {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        var out: [Int16] = []
        out.reserveCapacity(Int(file.length) * 2)
        let chunk: AVAudioFrameCount = 1 << 18
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return ([], format.sampleRate) }
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: chunk)
            guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { break }
            let left = data[0], right = data[min(1, channels - 1)]
            for i in 0..<Int(buffer.frameLength) {
                out.append(Int16(max(-1, min(1, left[i])) * 32_767))
                out.append(Int16(max(-1, min(1, right[i])) * 32_767))
            }
        }
        return (out, format.sampleRate)
    }

    /// Where the deck's timeline is now and how fast it moves (1 = normal, negative = reverse).
    /// `snap` jumps there at once (play, seek, cue); otherwise drift is corrected smoothly.
    /// `keyShiftCents` transposes on top of whatever speed does to the key (CDJ-3000 key shift).
    func follow(ms: Double, rate: Double, playing: Bool, loop: (Double, Double)?, snap: Bool, masterTempo: Bool, keyShiftCents: Int = 0) {
        self.masterTempo = masterTempo
        self.keyShiftCents = keyShiftCents
        let useKeylock = masterTempo && !scratching && playing
        keylock.rate = useKeylock ? Float(min(max(abs(rate), 1.0 / 32), 32)) : 1
        keylock.pitch = scratching ? 0 : Float(keyShiftCents)
        voice.follow(ms: ms, rate: rate, playing: playing, loop: loop, snap: snap, keylock: useKeylock)
        if playing, isLoaded, !engine.isRunning { try? engine.start() }
    }

    /// Scratch: the audio chases `ms` (the hand's position); nil lets go.
    func scratch(toMs ms: Double?) {
        scratching = ms != nil
        if scratching { keylock.rate = 1; keylock.pitch = 0 } else { keylock.pitch = Float(keyShiftCents) }
        voice.scratch(toMs: ms)
        if ms != nil, isLoaded, !engine.isRunning { try? engine.start() }
    }

    private static func select(_ uid: String, on engine: AVAudioEngine) {
        guard let id = AudioOutputs.deviceID(uid: uid) else { return }
        try? engine.outputNode.auAudioUnit.setDeviceID(id)
    }

    private static func defaultOutputUID() -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr else { return nil }
        return AudioOutputs.string(id, kAudioDevicePropertyDeviceUID)
    }
}

/// Second-order Butterworth section (transposed direct form II). Two in a row make a Linkwitz-Riley crossover.
struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    var z1: Float = 0, z2: Float = 0

    @inline(__always)
    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    static func lowPass(_ f: Double, sampleRate: Double) -> Biquad {
        let w = 2 * Double.pi * f / sampleRate, c = cos(w), alpha = sin(w) / (2 * 0.707_106_8), a0 = 1 + alpha
        return Biquad(b0: Float((1 - c) / 2 / a0), b1: Float((1 - c) / a0), b2: Float((1 - c) / 2 / a0),
                      a1: Float(-2 * c / a0), a2: Float((1 - alpha) / a0))
    }

    static func highPass(_ f: Double, sampleRate: Double) -> Biquad {
        let w = 2 * Double.pi * f / sampleRate, c = cos(w), alpha = sin(w) / (2 * 0.707_106_8), a0 = 1 + alpha
        return Biquad(b0: Float((1 + c) / 2 / a0), b1: Float(-(1 + c) / a0), b2: Float((1 + c) / 2 / a0),
                      a1: Float(-2 * c / a0), a2: Float((1 - alpha) / a0))
    }
}

/// Peak level shared with the meter tap.
final class Meter: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var peak: Float = 0

    func set(_ value: Float) {
        os_unfair_lock_lock(&lock)
        peak = max(value, peak * 0.6)
        os_unfair_lock_unlock(&lock)
    }

    func read() -> Float {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let value = peak
        peak *= 0.85
        return value
    }
}

/// The audio thread's side: samples, read position and how to move it.
final class Voice: @unchecked Sendable {
    private var lock = os_unfair_lock()
    private var samples: [Int16] = []
    private var frames = 0
    private var sampleRate = 44_100.0
    private var position = 0.0
    // Timeline reference from the deck.
    private var anchorFrame = 0.0
    private var anchorTime = 0.0
    private var rate = 0.0
    private var playing = false
    private var keylock = false
    private var loop: (Double, Double)?
    private var scratchTarget: Double?
    private var velocity = 0.0
    // 3-band isolator: Linkwitz-Riley crossovers at 250 Hz and 4 kHz; mid = what's left, so the bands sum back exactly.
    private var gainTarget: (low: Float, mid: Float, high: Float) = (1, 1, 1)
    private var gain: (low: Float, mid: Float, high: Float) = (1, 1, 1)
    private var lowL = (Biquad(), Biquad()), lowR = (Biquad(), Biquad())
    private var highL = (Biquad(), Biquad()), highR = (Biquad(), Biquad())

    func setEQ(low: Float, mid: Float, high: Float) {
        os_unfair_lock_lock(&lock)
        gainTarget = (low, mid, high)
        os_unfair_lock_unlock(&lock)
    }

    private func setUpFilters() {
        let lp = Biquad.lowPass(250, sampleRate: sampleRate), hp = Biquad.highPass(4_000, sampleRate: sampleRate)
        lowL = (lp, lp); lowR = (lp, lp)
        highL = (hp, hp); highR = (hp, hp)
    }

    @inline(__always)
    private func isolate(_ x: Float, _ low: inout (Biquad, Biquad), _ high: inout (Biquad, Biquad)) -> Float {
        let l = low.1.process(low.0.process(x))
        let h = high.1.process(high.0.process(x))
        return l * gain.low + (x - l - h) * gain.mid + h * gain.high
    }

    func install(samples: [Int16], channels: Int, sampleRate: Double) {
        os_unfair_lock_lock(&lock)
        self.samples = samples
        frames = samples.count / 2
        self.sampleRate = sampleRate
        position = 0
        playing = false
        scratchTarget = nil
        setUpFilters()
        os_unfair_lock_unlock(&lock)
    }

    func follow(ms: Double, rate: Double, playing: Bool, loop: (Double, Double)?, snap: Bool, keylock: Bool) {
        os_unfair_lock_lock(&lock)
        anchorFrame = ms / 1000 * sampleRate
        anchorTime = ProcessInfo.processInfo.systemUptime
        self.rate = rate
        self.playing = playing
        self.keylock = keylock
        self.loop = loop.map { ($0.0 / 1000 * sampleRate, $0.1 / 1000 * sampleRate) }
        if snap || !playing { position = anchorFrame }
        os_unfair_lock_unlock(&lock)
    }

    func scratch(toMs ms: Double?) {
        os_unfair_lock_lock(&lock)
        if let ms {
            if scratchTarget == nil { velocity = 0 }
            scratchTarget = ms / 1000 * sampleRate
        } else {
            scratchTarget = nil
        }
        os_unfair_lock_unlock(&lock)
    }

    /// Timeline position now, wrapping inside an active loop like the deck does.
    private func expected(at time: Double) -> Double {
        var f = anchorFrame + (time - anchorTime) * sampleRate * rate
        if let (start, end) = loop, end > start {
            let length = end - start
            if rate > 0, anchorFrame < end, f >= end { f = start + (f - start).truncatingRemainder(dividingBy: length) }
            if rate < 0, anchorFrame >= start, f < start { f = end - (start - f).truncatingRemainder(dividingBy: length) }
        }
        return f
    }

    func render(_ buffers: UnsafeMutableAudioBufferListPointer, count: Int) {
        guard buffers.count >= 1, let left = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let silent = frames == 0 || (!playing && scratchTarget == nil)
        if silent {
            for i in 0..<count { left[i] = 0; right?[i] = 0 }
            return
        }
        var step: Double
        if let target = scratchTarget {
            step = 0
            for i in 0..<count {
                // Chase the hand: aim to close the gap in ~25 ms, with some inertia like a platter.
                let wanted = max(-8, min(8, (target - position) / (sampleRate * 0.025)))
                velocity += (wanted - velocity) * 0.02
                position += velocity
                write(i, left, right)
            }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let target = expected(at: now)
        let error = target - position
        if abs(error) > sampleRate * 0.08 { position = target }
        // With Master Tempo the time-stretcher pulls frames faster or slower, so each pulled frame is one step.
        let base = keylock ? (rate < 0 ? -1.0 : 1.0) : rate
        step = base + (abs(error) > sampleRate * 0.08 ? 0 : error / (sampleRate * 0.3))
        for i in 0..<count {
            position += step
            if let (start, end) = loop, end > start {
                if step > 0, position >= end { position -= end - start }
                if step < 0, position < start { position += end - start }
            }
            write(i, left, right)
        }
    }

    @inline(__always)
    private func write(_ i: Int, _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?) {
        guard position >= 0, position < Double(frames - 1) else {
            left[i] = 0; right?[i] = 0
            return
        }
        let f = Int(position), t = Float(position - Double(f))
        let a = f * 2, b = a + 2
        let l = (Float(samples[a]) * (1 - t) + Float(samples[b]) * t) / 32_767
        let r = (Float(samples[a + 1]) * (1 - t) + Float(samples[b + 1]) * t) / 32_767
        // Glide the EQ gains so turning a knob doesn't click.
        gain.low += (gainTarget.low - gain.low) * 0.002
        gain.mid += (gainTarget.mid - gain.mid) * 0.002
        gain.high += (gainTarget.high - gain.high) * 0.002
        left[i] = isolate(l, &lowL, &highL)
        right?[i] = isolate(r, &lowR, &highR)
    }
}

/// Audio output devices (Core Audio).
enum AudioOutputs {
    struct Device: Identifiable, Hashable {
        var uid: String
        var name: String
        var id: String { uid }
    }

    static func list() -> [Device] {
        allDevices().compactMap { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr, size > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            return Device(uid: uid, name: string(id, kAudioObjectPropertyName) ?? uid)
        }
    }

    static func deviceID(uid: String) -> AudioDeviceID? {
        allDevices().first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    private static func allDevices() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
