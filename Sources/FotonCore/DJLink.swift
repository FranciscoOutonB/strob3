import Foundation

// Pro DJ Link packets (Pioneer CDJ/XDJ/DJM). Layouts follow the reverse-engineered documentation of
// the dysentery project and the Beat Link library (Deep Symmetry). Multi-byte numbers are big-endian.

public enum DJLink {
    public static let magic: [UInt8] = Array("Qspt1WmJOL".utf8)
    public static let announcePort: UInt16 = 50000
    public static let beatPort: UInt16 = 50001
    public static let statusPort: UInt16 = 50002

    static func isLink(_ b: [UInt8]) -> Bool { b.count > 0x0A && Array(b[0..<10]) == magic }

    static func u(_ b: [UInt8], _ offset: Int, _ size: Int) -> Int {
        guard offset + size <= b.count else { return 0 }
        return b[offset..<offset + size].reduce(0) { $0 << 8 | Int($1) }
    }

    static func name(_ b: [UInt8], _ offset: Int) -> String {
        guard offset + 20 <= b.count else { return "" }
        let bytes = b[offset..<offset + 20].prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    /// Pitch fields: 0x100000 = 0 %, 0 = −100 %, 0x200000 = +100 %.
    public static func pitchPercent(_ raw: Int) -> Double {
        (Double(raw) / Double(0x100000) - 1) * 100
    }

    // MARK: Packets

    /// Keep-alive (port 50000, type 0x06): who is on the network.
    public struct Announcement: Equatable, Sendable {
        public var name: String
        public var number: Int
        public var ip: String
    }

    /// Beat (port 50001, type 0x28): sent on every beat by playing players.
    public struct Beat: Equatable, Sendable {
        public var device: Int
        public var bpm: Double          // track BPM, without pitch
        public var pitch: Double        // percent
        public var beatInBar: Int
        public var nextBeatMs: Int
        public var effectiveBPM: Double { bpm * (1 + pitch / 100) }
    }

    /// Precise position (port 50001, type 0x0B, CDJ-3000): every 30 ms while a track is loaded.
    public struct Position: Equatable, Sendable {
        public var device: Int
        public var trackLengthSeconds: Int
        public var positionMs: Int
        public var pitch: Double        // percent
        public var effectiveBPM: Double?
    }

    /// CDJ status (port 50002, type 0x0A), ~5 per second, sent to devices that announce themselves.
    public struct Status: Equatable, Sendable {
        public var device: Int
        public var name: String
        public var trackSourcePlayer: Int
        public var trackSlot: Int
        public var trackType: Int
        public var rekordboxID: Int
        public var playState: Int
        public var isPlaying: Bool
        public var isMaster: Bool
        public var isSynced: Bool
        public var isOnAir: Bool
        public var pitch: Double
        public var bpm: Double?         // track BPM, without pitch
        public var beat: Int?           // beat number from 1, nil if unknown
        public var beatInBar: Int
        /// Cue countdown: beats to the next memory cue (0 on it, nil: none within 64 bars).
        public var beatsToCue: Int?

        // Fields beyond the basics (nexus / CDJ-3000). Defaults are what a plain playing deck sends.

        /// _Sync~n~_: set one above every other player's when this one gives up the tempo master role.
        public var syncNumber = 0
        /// _M~h~_: the device this master is handing the role to, nil when no handoff is under way.
        public var masterHandoffTo: Int?
        /// Synced but nudged: it follows the master's tempo, not its beats (flag bit 1).
        public var isBpmOnlySynced = false
        /// Pitch fader position (_Pitch~2~_), nil = same as `pitch`.
        public var faderPitch: Double?
        public var isReverse = false
        /// Jog mode: vinyl (true) or CDJ.
        public var isVinyl = true
        /// Looping in slip mode, so the player tracks two positions.
        public var isSlipping = false
        /// A hand holds the jog: P1 still says playing, P2 says stopped.
        public var isJogHeld = false
        /// Master Tempo (key lock).
        public var masterTempo = false
        /// Key of the track at the current tempo, before key shift (CDJ-3000).
        public var key: DJKey?
        /// Key shift in cents (CDJ-3000, ±1200 in steps of 100).
        public var keyShiftCents = 0
        /// Active loop (CDJ-3000): both ends in ms, and its length in whole beats.
        public var loopStartMs: Int?
        public var loopEndMs: Int?
        public var loopBeats = 0

        public var hasTrack: Bool { trackType != 0 && rekordboxID != 0 }
        /// Bars to the next memory cue, as the player shows them (00.1 = one beat to go → 1 bar).
        public var barsToCue: Int? { beatsToCue.map { ($0 + 3) / 4 } }
        public var isLooping: Bool { loopEndMs != nil }
        public var effectiveBPM: Double? { bpm.map { $0 * (1 + pitch / 100) } }
    }

    public enum Packet: Equatable, Sendable {
        case announcement(Announcement)
        case beat(Beat)
        case position(Position)
        case status(Status)
    }

    /// Parses a datagram received on any of the three ports.
    public static func parse(_ b: [UInt8]) -> Packet? {
        guard isLink(b) else { return nil }
        switch b[0x0A] {
        case 0x06 where b.count >= 0x30:
            let ip = "\(b[0x2C]).\(b[0x2D]).\(b[0x2E]).\(b[0x2F])"
            return .announcement(Announcement(name: name(b, 0x0C), number: Int(b[0x24]), ip: ip))
        case 0x28 where b.count >= 0x60:
            return .beat(Beat(device: Int(b[0x21]), bpm: Double(u(b, 0x5A, 2)) / 100, pitch: pitchPercent(u(b, 0x54, 4)),
                              beatInBar: Int(b[0x5C]), nextBeatMs: u(b, 0x24, 4)))
        case 0x0B where b.count >= 0x3C:
            var pitch = u(b, 0x2C, 4)
            if pitch >= 0x8000_0000 { pitch -= 0x1_0000_0000 }
            let bpm = u(b, 0x38, 4)
            return .position(Position(device: Int(b[0x21]), trackLengthSeconds: u(b, 0x24, 4), positionMs: u(b, 0x28, 4),
                                      pitch: Double(pitch) / 100, effectiveBPM: bpm == 0xFFFF_FFFF ? nil : Double(bpm) / 10))
        case 0x0A where b.count >= 0xD0:
            let flags = b[0x89]
            let bpmRaw = u(b, 0x92, 2)
            let beatRaw = u(b, 0xA0, 4)
            let countdown = u(b, 0xA4, 2)
            var s = Status(
                device: Int(b[0x21]), name: name(b, 0x0B),
                trackSourcePlayer: Int(b[0x28]), trackSlot: Int(b[0x29]), trackType: Int(b[0x2A]),
                rekordboxID: u(b, 0x2C, 4), playState: Int(b[0x7B]),
                isPlaying: flags & 0x40 != 0, isMaster: flags & 0x20 != 0, isSynced: flags & 0x10 != 0,
                isOnAir: flags & 0x08 != 0, pitch: pitchPercent(u(b, 0x8C, 4)),
                bpm: bpmRaw == 0xFFFF ? nil : Double(bpmRaw) / 100,
                beat: beatRaw == 0xFFFF_FFFF ? nil : beatRaw,
                beatInBar: Int(b[0xA6]),
                beatsToCue: countdown == 0x01FF ? nil : countdown)
            s.syncNumber = u(b, 0x84, 4)
            s.masterHandoffTo = b[0x9F] == 0xFF || b[0x9F] == 0 ? nil : Int(b[0x9F])
            s.isBpmOnlySynced = flags & 0x02 != 0
            s.faderPitch = pitchPercent(u(b, 0x98, 4))
            let p3 = b[0x9D]
            s.isReverse = p3 == 0x01 && s.isPlaying
            s.isVinyl = p3 != 0x0D
            s.isSlipping = p3 == 0x0B
            s.isJogHeld = s.isPlaying && b[0x8B] & 0x04 != 0
            if b.count >= 0x16C {
                s.masterTempo = b[0x158] == 1
                s.key = DJKey(bytes: Array(b[0x15C..<0x15F]))
                s.keyShiftCents = u(b, 0x164, 8) // 64-bit two's complement fills Int exactly
            }
            if b.count >= 0x1CA, u(b, 0x1BE, 4) != 0 {
                s.loopStartMs = u(b, 0x1B6, 4) * 65_536 / 1000
                s.loopEndMs = u(b, 0x1BE, 4) * 65_536 / 1000
                s.loopBeats = u(b, 0x1C8, 2)
            }
            return .status(s)
        default:
            return nil
        }
    }

    /// Our own keep-alive so players send us their status (layout of Beat Link's virtual CDJ).
    /// - Parameter deviceType: 1 for players, 2 for mixers.
    public static func keepAlive(name: String, device: Int, mac: [UInt8], ip: [UInt8], deviceType: UInt8 = 1) -> [UInt8] {
        var p: [UInt8] = magic + [0x06, 0x00]
        var n = Array(name.utf8.prefix(20))
        n += [UInt8](repeating: 0, count: 20 - n.count)
        p += n                                            // 0x0C–0x1F
        p += [0x01, 0x02, 0x00, 0x36, UInt8(device), deviceType] // 0x20–0x25
        p += (mac + [0, 0, 0, 0, 0, 0]).prefix(6)          // 0x26–0x2B
        p += (ip + [0, 0, 0, 0]).prefix(4)                 // 0x2C–0x2F
        p += [0x02, 0x00, 0x00, 0x00, 0x01, 0x64]          // 0x30–0x35
        return p
    }
}

// MARK: - Player state

/// A memory point, loop or hot cue in a track.
public struct DJCue: Codable, Hashable, Sendable {
    /// 0 for memory points, 1… for hot cues A, B…
    public var hotCue: Int
    public var isLoop: Bool
    public var positionMs: Int
    public var loopEndMs: Int?
    public var name: String
    /// RGB 0…255, nil if the cue has no color.
    public var color: [UInt8]?

    public init(hotCue: Int, isLoop: Bool, positionMs: Int, loopEndMs: Int? = nil, name: String = "", color: [UInt8]? = nil) {
        self.hotCue = hotCue
        self.isLoop = isLoop
        self.positionMs = positionMs
        self.loopEndMs = loopEndMs
        self.name = name
        self.color = color
    }

    public var label: String {
        if hotCue > 0 { return String(UnicodeScalar(UInt8(64 + min(hotCue, 26)))) + (name.isEmpty ? "" : " " + name) }
        return isLoop ? "Loop" + (name.isEmpty ? "" : " " + name) : (name.isEmpty ? "Memoria" : name)
    }
}

public struct BeatGridEntry: Codable, Hashable, Sendable {
    public var beatInBar: Int
    public var bpm: Double
    public var timeMs: Int
}

/// Everything known about a loaded track.
public struct TrackMetadata: Codable, Hashable, Sendable {
    public var title = ""
    public var artist = ""
    public var album = ""
    public var durationSeconds = 0
    public var bpm: Double?
    public var key = ""
    public var cues: [DJCue] = []
    public var beatGrid: [BeatGridEntry] = []
    /// 400 columns, height 0…31.
    public var waveformPreview: [UInt8] = []
    /// 150 per second: low 5 bits height, top 3 bits whiteness.
    public var waveformDetail: [UInt8] = []
    /// 150 per second, color (PWV5): bits 15–13 red, 12–10 green, 9–7 blue, 6–2 height.
    public var colorWaveform: [UInt16] = []
    /// Phrase analysis: intro, build, drop, break…
    public var structure: SongStructure?
    /// Artwork id the dbserver reports for the track (0/nil = none), and the image (JPEG/PNG).
    public var artworkID: Int?
    public var artwork: Data?

    public init() {}

    /// Time in ms of beat `n` (1-based) from the beat grid.
    public func time(ofBeat n: Int) -> Int? {
        guard n >= 1, n <= beatGrid.count else { return nil }
        return beatGrid[n - 1].timeMs
    }
}

/// Identifies a track on the network: which player/slot it was loaded from and its rekordbox id.
public struct TrackKey: Hashable, Sendable {
    public var player: Int
    public var slot: Int
    public var trackType: Int
    public var rekordboxID: Int

    public init(player: Int, slot: Int, trackType: Int, rekordboxID: Int) {
        self.player = player
        self.slot = slot
        self.trackType = trackType
        self.rekordboxID = rekordboxID
    }
}

public struct DJPlayer: Equatable, Sendable {
    public var number: Int
    public var name = ""
    public var ip = ""
    public var lastSeen = 0.0
    public var status: DJLink.Status?
    /// Last precise position and when it arrived (CDJ-3000).
    public var precise: DJLink.Position?
    public var preciseAt = 0.0
    /// Last beat packet and when it arrived.
    public var lastBeat: DJLink.Beat?
    public var lastBeatAt = 0.0
    public var metadata: TrackMetadata?

    public init(number: Int) { self.number = number }

    public var trackKey: TrackKey? {
        guard let s = status, s.hasTrack else { return nil }
        return TrackKey(player: s.trackSourcePlayer, slot: s.trackSlot, trackType: s.trackType, rekordboxID: s.rekordboxID)
    }

    public var isPlaying: Bool { status?.isPlaying ?? false }
    public var isMaster: Bool { status?.isMaster ?? false }
    public var isOnAir: Bool { status?.isOnAir ?? false }
    public var pitch: Double { precise?.pitch ?? status?.pitch ?? 0 }
    public var effectiveBPM: Double? { precise?.effectiveBPM ?? status?.effectiveBPM ?? lastBeat?.effectiveBPM }

    /// Playhead in ms at `time`. Precise packets win; otherwise the beat grid places the current beat,
    /// and as a last resort the beat number and BPM give an estimate. Interpolated while playing.
    public func positionMs(at time: Double) -> Int? {
        let speed = isPlaying ? 1 + pitch / 100 : 0
        if let precise, time - preciseAt < 0.5 {
            return precise.positionMs + Int((time - preciseAt) * 1000 * speed)
        }
        guard let beat = status?.beat, beat >= 1 else { return nil }
        let base: Int
        if let t = metadata?.time(ofBeat: beat) {
            base = t
        } else if let bpm = status?.bpm, bpm > 0 {
            base = Int(Double(beat - 1) * 60_000 / bpm)
        } else {
            return nil
        }
        // Time since that beat started, from the last beat packet of this player.
        let since = lastBeat != nil && time - lastBeatAt < 2 ? (time - lastBeatAt) * 1000 * speed : 0
        return base + Int(since)
    }
}

/// Folds packets into the per-player state.
public struct DJLinkState: Sendable {
    public private(set) var players: [Int: DJPlayer] = [:]

    public init() {}

    public static let forgetAfter = 5.0

    /// Applies a packet at `time` (seconds). Returns the players whose loaded track changed.
    @discardableResult
    public mutating func apply(_ packet: DJLink.Packet, at time: Double) -> [Int] {
        switch packet {
        case .announcement(let a):
            guard (1...6).contains(a.number) else { return [] } // players only (mixer is 33, computers others)
            players[a.number, default: DJPlayer(number: a.number)].name = a.name
            players[a.number]?.ip = a.ip
            players[a.number]?.lastSeen = time
            return []
        case .beat(let b):
            guard (1...6).contains(b.device) else { return [] }
            players[b.device, default: DJPlayer(number: b.device)].lastBeat = b
            players[b.device]?.lastBeatAt = time
            players[b.device]?.lastSeen = time
            return []
        case .position(let p):
            guard (1...6).contains(p.device) else { return [] }
            players[p.device, default: DJPlayer(number: p.device)].precise = p
            players[p.device]?.preciseAt = time
            players[p.device]?.lastSeen = time
            return []
        case .status(let s):
            guard (1...6).contains(s.device) else { return [] }
            var player = players[s.device] ?? DJPlayer(number: s.device)
            let oldKey = player.trackKey
            if player.name.isEmpty { player.name = s.name }
            player.status = s
            player.lastSeen = time
            if player.trackKey != oldKey {
                player.metadata = nil
                player.precise = nil
            }
            players[s.device] = player
            return player.trackKey != oldKey ? [s.device] : []
        }
    }

    public mutating func setMetadata(_ metadata: TrackMetadata, for key: TrackKey) {
        for (n, p) in players where p.trackKey == key { players[n]?.metadata = metadata }
    }

    public mutating func expire(at time: Double) {
        players = players.filter { time - $0.value.lastSeen < Self.forgetAfter }
    }

    public mutating func reset() { players = [:] }

    public var master: DJPlayer? { players.values.first { $0.isMaster } }
}

/// Shown wherever Foton talks about Pro DJ Link: compatibility only, no affiliation.
public enum ProDJLinkNotice {
    public static let short = "Compatible con Pro DJ Link. No afiliado ni respaldado por AlphaTheta/Pioneer DJ."
    public static let full = """
    Foton es compatible con equipos que usan Pro DJ Link. No está afiliado, patrocinado ni respaldado \
    por AlphaTheta Corporation ni Pioneer DJ. Pioneer DJ, CDJ, DJM, rekordbox y PRO DJ LINK son marcas \
    de sus respectivos dueños y se mencionan solo para indicar compatibilidad.
    """
}

public extension DJLink {
    /// Player number to ask a dbserver with. CDJ-2000s only answer numbers 1–4: a free one if there is,
    /// otherwise (only when `posing` is on) another real player, not the one being asked. 5–6 last
    /// (only CDJ-3000s accept them).
    static func requesterNumber(target: Int, players: Set<Int>, posing: Bool = false) -> Int? {
        if let free = [4, 3, 2, 1].first(where: { !players.contains($0) }) { return free }
        if posing, let other = [1, 2, 3, 4].first(where: { $0 != target && players.contains($0) }) { return other }
        return [5, 6].first { !players.contains($0) }
    }
}
