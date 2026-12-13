import Foundation

/// What the music is doing right now, 0…1 per band.
public struct AudioBands: Equatable, Sendable {
    public var low = 0.0
    public var mid = 0.0
    public var high = 0.0
    /// Overall loudness.
    public var level = 0.0

    public init(low: Double = 0, mid: Double = 0, high: Double = 0, level: Double = 0) {
        self.low = low
        self.mid = mid
        self.high = high
        self.level = level
    }

    public func value(_ band: AudioBand) -> Double {
        switch band {
        case .low, .kick: low
        case .mid: mid
        case .high, .hat: high
        case .level, .hit: level
        }
    }
}

/// A source for a link: a continuous band, or hits detected on one.
public enum AudioBand: String, Codable, CaseIterable, Sendable {
    case low, mid, high, level
    /// Hits on the lows (kick), the highs (hats/snare crack) and the whole level.
    case kick, hat, hit

    public var label: String {
        switch self {
        case .low: "Graves"
        case .mid: "Medios"
        case .high: "Agudos"
        case .level: "Nivel"
        case .kick: "Golpe de graves (kick)"
        case .hat: "Golpe de agudos (hats)"
        case .hit: "Golpe general"
        }
    }

    public var isTrigger: Bool { self == .kick || self == .hat || self == .hit }
}

extension AudioBands {
    /// Bands from rekordbox's color waveform (PWV5: 150 entries per second; red ≈ lows, green ≈ mids,
    /// blue ≈ highs, plus the height). Averages a few entries around `ms` so it isn't jittery.
    public static func fromWaveform(_ wave: [UInt16], atMs ms: Double, window: Int = 2) -> AudioBands {
        guard !wave.isEmpty else { return AudioBands() }
        let center = Int(ms * 150 / 1000)
        let lower = max(center - window, 0), upper = min(center + window, wave.count - 1)
        guard ms >= 0, lower <= upper else { return AudioBands() }
        let range = lower...upper
        var b = AudioBands()
        for i in range {
            let e = wave[i]
            let height = Double((e >> 2) & 0x1F) / 31
            // The color says how the energy splits; the height says how much there is.
            b.low += Double(e >> 13 & 7) / 7 * height
            b.mid += Double(e >> 10 & 7) / 7 * height
            b.high += Double(e >> 7 & 7) / 7 * height
            b.level += height
        }
        let n = Double(range.count)
        return AudioBands(low: b.low / n, mid: b.mid / n, high: b.high / n, level: b.level / n)
    }
}

/// Smooths a value with separate attack and release times.
public struct Envelope: Sendable {
    public private(set) var value = 0.0

    public init() {}

    public mutating func step(_ target: Double, dt: Double, attack: Double, release: Double) -> Double {
        let time = target > value ? attack : release
        let k = time <= 0 ? 1 : 1 - exp(-dt / time)
        value += (target - value) * k
        return value
    }
}

/// Detects hits: a jump above the recent average, with a short dead time.
public struct OnsetDetector: Sendable {
    private var average: Double?
    private var lastHit = -Double.infinity

    public init() {}

    /// - Parameter sensitivity: 0…1 (higher = more hits).
    public mutating func step(_ value: Double, time: Double, sensitivity: Double = 0.5) -> Bool {
        // The first frame only sets the average, so starting mid-song isn't a hit.
        guard let current = average else {
            average = value
            return false
        }
        let threshold = 1.25 + (1 - sensitivity) * 0.9
        let hit = value > current * threshold + 0.04 && time - lastHit > 0.09
        average = current + (value - current) * 0.08
        if hit { lastHit = time }
        return hit
    }
}

/// What a link moves.
public enum AudioTarget: Codable, Hashable, Sendable {
    /// Dimmer of a group's fixtures (optionally only some cells).
    case groupDimmer(UUID, cells: [Int])
    case executorLevel(UUID)
    case phaserSize(UUID)
    case phaserSpeed(UUID)
    case master
    /// On hits: a short blinder, a short strobe burst, or GO on a cue list.
    case blinder
    case strobe
    case go(UUID)

    public var isTrigger: Bool {
        switch self {
        case .blinder, .strobe, .go: true
        default: false
        }
    }
}

/// One audio-reactive rule: a band drives a parameter.
public struct AudioLink: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var enabled = true
    public var source: AudioBand
    public var target: AudioTarget
    /// Input gain before the threshold.
    public var gain = 1.0
    /// Below this (after gain) counts as silence.
    public var threshold = 0.1
    /// Output range: silence → min, full → max (for a dimmer: 0.2…1 keeps a floor).
    public var min = 0.0
    public var max = 1.0
    /// Seconds.
    public var attack = 0.01
    public var release = 0.15
    /// Hit sensitivity for trigger sources.
    public var sensitivity = 0.5

    public init(source: AudioBand, target: AudioTarget) {
        self.source = source
        self.target = target
        if source.isTrigger { release = 0.25 }
    }

    /// Band value → output (min…max), before smoothing.
    public func map(_ input: Double) -> Double {
        let x = Swift.max(0, input * gain - threshold) / Swift.max(1 - threshold, 0.01)
        return min + (max - min) * Swift.min(x, 1)
    }
}

/// Runs every link each engine frame: smoothed values for continuous targets, hits for triggers.
public struct AudioReactor: Sendable {
    public struct Output: Sendable {
        /// Multipliers per fixture (dimmer), per cell when the link names cells.
        public var fixtureDimmer: [UUID: Double] = [:]
        public var cellDimmer: [UUID: [Int: Double]] = [:]
        public var executorLevel: [UUID: Double] = [:]
        public var phaserSize: [UUID: Double] = [:]
        public var phaserSpeed: [UUID: Double] = [:]
        public var master: Double?
        public var blinder = false
        public var strobe = false
        public var go: [UUID] = []
        /// Value of each link (for meters).
        public var linkValues: [UUID: Double] = [:]
    }

    private var envelopes: [UUID: Envelope] = [:]
    private var detectors: [AudioBand: OnsetDetector] = [:]
    private var lastTime: Double?
    public private(set) var hits: Set<AudioBand> = []

    public init() {}

    /// `externalKick`: kicks detected by the source itself (R3NE Bands); replaces the detector on the lows.
    public mutating func step(bands: AudioBands, links: [AudioLink], groups: [FixtureGroup], time: Double,
                              externalKick: Bool? = nil) -> Output {
        let dt = Swift.min(Swift.max(time - (lastTime ?? time), 0), 0.1)
        lastTime = time
        // Hits per trigger band (detected once per frame, shared by every link using it).
        hits = []
        for band in [AudioBand.kick, .hat, .hit] {
            if band == .kick, let externalKick {
                if externalKick { hits.insert(.kick) }
                continue
            }
            let sensitivity = links.filter { $0.source == band }.map(\.sensitivity).max() ?? 0.5
            if detectors[band, default: OnsetDetector()].step(bands.value(band), time: time, sensitivity: sensitivity) {
                hits.insert(band)
            }
        }
        var out = Output()
        let groupsByID = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for link in links where link.enabled {
            // Triggers become a 1 that decays with the release time; bands follow their value.
            let raw = link.source.isTrigger ? (hits.contains(link.source) ? 1 : 0) : bands.value(link.source)
            let target = link.source.isTrigger ? (raw > 0 ? link.max : link.min) : link.map(raw)
            let value = envelopes[link.id, default: Envelope()].step(target, dt: dt, attack: link.attack, release: link.release)
            out.linkValues[link.id] = value
            switch link.target {
            case .groupDimmer(let id, let cells):
                for fixture in groupsByID[id]?.fixtureIDs ?? [] {
                    if cells.isEmpty {
                        out.fixtureDimmer[fixture] = (out.fixtureDimmer[fixture] ?? 1) * value
                    } else {
                        for c in cells { out.cellDimmer[fixture, default: [:]][c] = (out.cellDimmer[fixture]?[c] ?? 1) * value }
                    }
                }
            case .executorLevel(let id): out.executorLevel[id] = value
            case .phaserSize(let id): out.phaserSize[id] = value
            case .phaserSpeed(let id): out.phaserSpeed[id] = value
            case .master: out.master = (out.master ?? 1) * value
            case .blinder: if value > (link.min + link.max) / 2 { out.blinder = true }
            case .strobe: if value > (link.min + link.max) / 2 { out.strobe = true }
            case .go(let list): if hits.contains(link.source) { out.go.append(list) }
            }
        }
        return out
    }

    public mutating func reset() {
        envelopes = [:]
        detectors = [:]
        lastTime = nil
    }
}
