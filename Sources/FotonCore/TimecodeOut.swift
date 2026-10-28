import Foundation

/// An SMPTE timecode position.
public struct Timecode: Equatable, Sendable {
    public var hours: Int
    public var minutes: Int
    public var seconds: Int
    public var frames: Int

    public init(hours: Int, minutes: Int, seconds: Int, frames: Int) {
        self.hours = hours
        self.minutes = minutes
        self.seconds = seconds
        self.frames = frames
    }

    /// Non-drop timecode for a time in ms (same counting as `TimecodeRate.format`).
    public init(ms: Int, rate: TimecodeRate) {
        let total = Int((Double(max(ms, 0)) / 1000 * rate.framesPerSecond).rounded(.down))
        frames = total % rate.nominal
        let s = total / rate.nominal
        seconds = s % 60
        minutes = s / 60 % 60
        hours = s / 3600 % 24
    }

    /// Frame count since 00:00:00:00.
    public func frameNumber(rate: TimecodeRate) -> Int {
        ((hours * 60 + minutes) * 60 + seconds) * rate.nominal + frames
    }
}

extension TimecodeRate {
    /// Rate code used by MTC, LTC user flags and ArtTimeCode: 0 = 24, 1 = 25, 2 = 29.97, 3 = 30.
    public var smpteType: UInt8 {
        switch self {
        case .fps24: 0
        case .fps25: 1
        case .fps2997: 2
        case .fps30: 3
        }
    }
}

/// Art-Net OpTimeCode (0x9700).
public enum ArtTimeCode {
    public static func packet(_ tc: Timecode, rate: TimecodeRate) -> [UInt8] {
        Array("Art-Net".utf8) + [0, 0x00, 0x97, 0, 14, 0, 0,
                                 UInt8(tc.frames), UInt8(tc.seconds), UInt8(tc.minutes), UInt8(tc.hours), rate.smpteType]
    }
}

/// MIDI Time Code messages.
public enum MTC {
    /// Quarter-frame message `piece` (0…7) for `tc`: [0xF1, data].
    public static func quarterFrame(_ piece: Int, _ tc: Timecode, rate: TimecodeRate) -> [UInt8] {
        let value: Int
        switch piece {
        case 0: value = tc.frames & 0x0F
        case 1: value = tc.frames >> 4 & 0x01
        case 2: value = tc.seconds & 0x0F
        case 3: value = tc.seconds >> 4 & 0x03
        case 4: value = tc.minutes & 0x0F
        case 5: value = tc.minutes >> 4 & 0x03
        case 6: value = tc.hours & 0x0F
        default: value = Int(rate.smpteType) << 1 | (tc.hours >> 4 & 0x01)
        }
        return [0xF1, UInt8(piece << 4 | value)]
    }

    /// Full-frame SysEx, sent when the position jumps so receivers relocate at once.
    public static func fullFrame(_ tc: Timecode, rate: TimecodeRate) -> [UInt8] {
        [0xF0, 0x7F, 0x7F, 0x01, 0x01, rate.smpteType << 5 | UInt8(tc.hours & 0x1F),
         UInt8(tc.minutes), UInt8(tc.seconds), UInt8(tc.frames), 0xF7]
    }

    /// Rebuilds the timecode carried by eight quarter frames (pieces 0…7 in order).
    public static func decode(_ pieces: [UInt8]) -> Timecode? {
        guard pieces.count == 8 else { return nil }
        let v = pieces.map { Int($0 & 0x0F) }
        return Timecode(hours: v[6] | (v[7] & 1) << 4, minutes: v[4] | v[5] << 4,
                        seconds: v[2] | v[3] << 4, frames: v[0] | v[1] << 4)
    }
}

/// Linear timecode audio: 80-bit frames sent as biphase mark code.
public struct LTCEncoder: Sendable {
    public let sampleRate: Double
    public var rate: TimecodeRate
    public var amplitude: Float = 0.5

    private var bits: [Bool] = []
    private var bit = 0
    /// Position inside the current bit cell, in samples.
    private var cell = 0.0
    private var level: Float = 1
    private var halfFlipped = false

    public init(sampleRate: Double, rate: TimecodeRate) {
        self.sampleRate = sampleRate
        self.rate = rate
    }

    /// The 80 bits of one frame, LSB first, ending with the sync word.
    public static func frameBits(_ tc: Timecode, rate: TimecodeRate) -> [Bool] {
        var b = [Bool](repeating: false, count: 80)
        func put(_ value: Int, at start: Int, count: Int) {
            for i in 0..<count { b[start + i] = value >> i & 1 == 1 }
        }
        put(tc.frames % 10, at: 0, count: 4)
        put(tc.frames / 10, at: 8, count: 2)
        put(tc.seconds % 10, at: 16, count: 4)
        put(tc.seconds / 10, at: 24, count: 3)
        put(tc.minutes % 10, at: 32, count: 4)
        put(tc.minutes / 10, at: 40, count: 3)
        put(tc.hours % 10, at: 48, count: 4)
        put(tc.hours / 10, at: 56, count: 2)
        // Sync word 0011 1111 1111 1101 (bits 64…79).
        let sync: [Bool] = [false, false, true, true, true, true, true, true, true, true, true, true, true, true, false, true]
        for (i, s) in sync.enumerated() { b[64 + i] = s }
        // Polarity correction: an even number of zeros keeps every frame starting on the same edge.
        let zeros = b.filter { !$0 }.count
        let polarityBit = rate == .fps25 ? 59 : 27
        if zeros % 2 == 1 { b[polarityBit] = true }
        return b
    }

    /// Fills `count` samples. `next` gives the timecode of each new frame, or nil for silence.
    public mutating func render(into out: UnsafeMutablePointer<Float>, count: Int, next: () -> Timecode?) {
        let samplesPerBit = sampleRate / rate.framesPerSecond / 80
        for i in 0..<count {
            if bits.isEmpty {
                guard let tc = next() else { out[i] = 0; continue }
                bits = Self.frameBits(tc, rate: rate)
                bit = 0
                cell = 0
                level = -level // every bit cell starts with a transition
                halfFlipped = false
            }
            // A one has a second transition in the middle of its cell.
            if bits[bit], !halfFlipped, cell >= samplesPerBit / 2 {
                level = -level
                halfFlipped = true
            }
            out[i] = level * amplitude
            cell += 1
            if cell >= samplesPerBit {
                cell -= samplesPerBit
                bit += 1
                halfFlipped = false
                if bit >= 80 {
                    bits = []
                } else {
                    level = -level
                }
            }
        }
    }
}

/// Where the timecode is right now, shared between the engine (main thread) and the generators
/// running on their own clocks. Times are host seconds (`ProcessInfo.systemUptime`).
public final class TimecodeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var baseMs: Double?
    private var baseTime = 0.0
    private var running = false
    private var jumped = false
    public private(set) var rate: TimecodeRate = .fps25

    public init() {}

    /// - Parameters:
    ///   - ms: timecode position, nil when there's nothing to send.
    ///   - running: the position advances on its own between updates.
    public func update(ms: Int?, running: Bool, rate: TimecodeRate, at time: Double = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        defer { lock.unlock() }
        if let ms {
            let expected = current(at: time)
            if expected.map({ abs($0 - Double(ms)) > 250 }) ?? true { jumped = true }
            baseMs = Double(ms)
        } else {
            baseMs = nil
        }
        baseTime = time
        self.running = running
        self.rate = rate
    }

    /// Position in ms now, or nil.
    public func now(at time: Double = ProcessInfo.processInfo.systemUptime) -> (ms: Double, running: Bool, rate: TimecodeRate)? {
        lock.lock()
        defer { lock.unlock() }
        return current(at: time).map { ($0, running, rate) }
    }

    /// True once after the position jumped (seek, new track).
    public func takeJump() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        defer { jumped = false }
        return jumped
    }

    private func current(at time: Double) -> Double? {
        guard let baseMs else { return nil }
        return running ? baseMs + (time - baseTime) * 1000 : baseMs
    }
}

/// Beat position shared with the MIDI clock generator.
public final class BeatClock: @unchecked Sendable {
    private let lock = NSLock()
    private var beats = 0.0
    private var bpm = 120.0
    private var time = 0.0

    public init() {}

    public func update(beats: Double, bpm: Double, at time: Double = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        self.beats = beats
        self.bpm = bpm
        self.time = time
        lock.unlock()
    }

    public func beats(at time: Double = ProcessInfo.processInfo.systemUptime) -> Double {
        lock.lock()
        defer { lock.unlock() }
        return beats + (time - self.time) * bpm / 60
    }
}

/// Follows an incoming MIDI clock (24 pulses per quarter note).
public struct MIDIClockFollower: Sendable {
    private var pulses: [Double] = []
    public private(set) var pulseCount = 0
    public private(set) var running = false

    public init() {}

    public mutating func start() {
        running = true
        pulseCount = 0
        pulses = []
    }

    public mutating func stop() {
        running = false
    }

    /// Registers a 0xF8 pulse. Returns the tempo once there's a beat's worth of pulses.
    public mutating func pulse(at time: Double) -> Double? {
        pulseCount += 1
        pulses.append(time)
        if pulses.count > 49 { pulses.removeFirst(pulses.count - 49) }
        guard pulses.count >= 25, let first = pulses.first, let last = pulses.last, last > first else { return nil }
        let perPulse = (last - first) / Double(pulses.count - 1)
        let bpm = 60 / (perPulse * 24)
        return TapTempo.range.contains(bpm) ? bpm : nil
    }

    /// True on the pulse that starts a beat (counting from the last Start).
    public var isOnBeat: Bool { running && pulseCount % 24 == 1 }
}

extension Timecode {
    /// Timecode of a frame count since 00:00:00:00.
    public init(frame: Int, rate: TimecodeRate) {
        let f = max(frame, 0)
        frames = f % rate.nominal
        let s = f / rate.nominal
        seconds = s % 60
        minutes = s / 60 % 60
        hours = s / 3600 % 24
    }
}

/// MIDI 1.0 byte messages as Universal MIDI Packets (group 0), for CoreMIDI's event-list API.
public enum UMP {
    public static func words(_ bytes: [UInt8]) -> [UInt32] {
        guard let status = bytes.first else { return [] }
        if status == 0xF0 {
            // SysEx: 7-bit payload without F0/F7, in packets of up to 6 bytes (two words each).
            let payload = Array(bytes.dropFirst().prefix { $0 != 0xF7 })
            let chunks = stride(from: 0, to: max(payload.count, 1), by: 6).map { Array(payload[$0..<min($0 + 6, payload.count)]) }
            var out: [UInt32] = []
            for (i, chunk) in chunks.enumerated() {
                let kind: UInt32 = chunks.count == 1 ? 0 : i == 0 ? 1 : i == chunks.count - 1 ? 3 : 2
                var b = chunk + [UInt8](repeating: 0, count: 6 - chunk.count)
                b = b.map { $0 & 0x7F }
                out.append(0x3000_0000 | kind << 20 | UInt32(chunk.count) << 16 | UInt32(b[0]) << 8 | UInt32(b[1]))
                out.append(UInt32(b[2]) << 24 | UInt32(b[3]) << 16 | UInt32(b[4]) << 8 | UInt32(b[5]))
            }
            return out
        }
        let d1 = bytes.count > 1 ? UInt32(bytes[1]) : 0
        let d2 = bytes.count > 2 ? UInt32(bytes[2]) : 0
        let type: UInt32 = status >= 0xF0 ? 0x1 : 0x2
        return [type << 28 | UInt32(status) << 16 | d1 << 8 | d2]
    }
}
