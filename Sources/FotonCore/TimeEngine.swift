import Foundation

/// SMPTE-style frame rates for displaying and sending timecode.
public enum TimecodeRate: String, Codable, CaseIterable, Sendable {
    case fps24 = "24"
    case fps25 = "25"
    case fps2997 = "29.97 ND"
    case fps30 = "30"

    public var framesPerSecond: Double {
        switch self {
        case .fps24: 24
        case .fps25: 25
        case .fps2997: 30000.0 / 1001
        case .fps30: 30
        }
    }

    /// Frames counted per labelled second (non-drop).
    public var nominal: Int { Int(framesPerSecond.rounded()) }

    /// "HH:MM:SS:FF" for a time in ms.
    public func format(_ ms: Int) -> String {
        let frames = Int((Double(max(ms, 0)) / 1000 * framesPerSecond).rounded(.down))
        let ff = frames % nominal
        let total = frames / nominal
        return String(format: "%02d:%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60, ff)
    }
}

/// Something that happens when a track reaches a position.
public struct TrackTrigger: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    /// Position in the track, ms.
    public var timeMs: Int
    /// Any Foton command line ("goto cue 3", "group 2 preset 4.1", "go seq 2"…).
    public var command: String
    public var enabled = true

    public init(name: String, timeMs: Int, command: String) {
        self.name = name
        self.timeMs = timeMs
        self.command = command
    }
}

/// A track of the showlist: where its timecode starts and what it triggers.
public struct ShowTrack: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var title: String
    public var artist: String
    /// Matches this rekordbox id when the title is unknown (no metadata).
    public var rekordboxID: Int?
    /// Timecode at the start of the track (ms): the track's position is added to it.
    public var offsetMs: Int
    public var triggers: [TrackTrigger] = []
    /// Commands for specific blocks of this track, by phrase index. Wins over the global block rules.
    public var blockAssignments: [Int: String] = [:]

    public init(title: String, artist: String, rekordboxID: Int? = nil, offsetMs: Int = 0) {
        self.title = title
        self.artist = artist
        self.rekordboxID = rekordboxID
        self.offsetMs = offsetMs
    }

    private enum CodingKeys: String, CodingKey { case id, title, artist, rekordboxID, offsetMs, triggers, blockAssignments }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        rekordboxID = try c.decodeIfPresent(Int.self, forKey: .rekordboxID)
        offsetMs = try c.decodeIfPresent(Int.self, forKey: .offsetMs) ?? 0
        triggers = try c.decodeIfPresent([TrackTrigger].self, forKey: .triggers) ?? []
        blockAssignments = try c.decodeIfPresent([Int: String].self, forKey: .blockAssignments) ?? [:]
    }

    public func matches(_ metadata: TrackMetadata?, rekordboxID id: Int?) -> Bool {
        if let metadata, !title.isEmpty {
            return metadata.title.caseInsensitiveCompare(title) == .orderedSame
                && (artist.isEmpty || metadata.artist.caseInsensitiveCompare(artist) == .orderedSame)
        }
        return rekordboxID != nil && rekordboxID == id
    }
}

/// Which player drives the timecode and triggers.
public enum TimeSource: Codable, Hashable, Sendable {
    case master
    case player(Int)
}

public struct Showlist: Codable, Hashable, Sendable {
    public var tracks: [ShowTrack] = []
    public var source: TimeSource = .master
    public var rate: TimecodeRate = .fps30
    /// Follow the tempo master: show BPM and beat phase lock to the DJ.
    public var followMasterBPM = true
    public var triggersEnabled = true
    /// Fire commands when song blocks start (rekordbox phrase analysis).
    public var blocksEnabled = true
    /// One rule per block kind; empty commands do nothing.
    public var phraseRules: [PhraseRule] = PhraseKind.allCases.map { PhraseRule(kind: $0) }
    /// During an "Up" block, a strobe that speeds up towards the drop.
    public var autoBuildUp = false
    /// When a "Chorus" (drop) starts, a one-beat blinder hit.
    public var autoDrop = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case tracks, source, rate, followMasterBPM, triggersEnabled, blocksEnabled, phraseRules, autoBuildUp, autoDrop
    }

    /// Fields added later are optional so shows keep opening.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tracks = try c.decodeIfPresent([ShowTrack].self, forKey: .tracks) ?? []
        source = try c.decodeIfPresent(TimeSource.self, forKey: .source) ?? .master
        rate = try c.decodeIfPresent(TimecodeRate.self, forKey: .rate) ?? .fps30
        followMasterBPM = try c.decodeIfPresent(Bool.self, forKey: .followMasterBPM) ?? true
        triggersEnabled = try c.decodeIfPresent(Bool.self, forKey: .triggersEnabled) ?? true
        blocksEnabled = try c.decodeIfPresent(Bool.self, forKey: .blocksEnabled) ?? true
        autoBuildUp = try c.decodeIfPresent(Bool.self, forKey: .autoBuildUp) ?? false
        autoDrop = try c.decodeIfPresent(Bool.self, forKey: .autoDrop) ?? false
        let rules = try c.decodeIfPresent([PhraseRule].self, forKey: .phraseRules) ?? []
        // Keep one rule per kind, adding kinds introduced later.
        phraseRules = PhraseKind.allCases.map { kind in rules.first { $0.kind == kind } ?? PhraseRule(kind: kind) }
    }

    public func rule(for kind: PhraseKind) -> PhraseRule {
        phraseRules.first { $0.kind == kind } ?? PhraseRule(kind: kind)
    }

    public func track(for metadata: TrackMetadata?, rekordboxID: Int?) -> ShowTrack? {
        tracks.first { $0.matches(metadata, rekordboxID: rekordboxID) }
    }

    /// Next free offset: one hour per track, so each track has its own timecode range.
    public var nextOffsetMs: Int {
        ((tracks.map(\.offsetMs).max() ?? -3_600_000) + 3_600_000)
    }
}

/// Detects trigger crossings while a track plays forward. Seeks, track changes and big jumps
/// re-arm without firing everything in between.
public struct TriggerTracker: Sendable {
    private var trackID: UUID?
    private var lastMs: Int?

    public init() {}

    /// Largest forward step treated as normal playback (≈ a dropped frame or two at 40 Hz, plus margin).
    public static let maxStepMs = 1500

    public mutating func update(track: ShowTrack?, positionMs: Int?) -> [TrackTrigger] {
        defer {
            trackID = track?.id
            lastMs = positionMs
        }
        guard let track, let now = positionMs, track.id == trackID, let last = lastMs,
              now > last, now - last <= Self.maxStepMs else { return [] }
        return track.triggers.filter { $0.enabled && $0.timeMs > last && $0.timeMs <= now }.sorted { $0.timeMs < $1.timeMs }
    }

    public mutating func reset() {
        trackID = nil
        lastMs = nil
    }
}

// MARK: - Simulator

/// Fake CDJs that produce the same packets and metadata as real players, for rehearsing a show
/// (or trying the time engine) without hardware.
public struct DJLinkSimulator: Sendable {
    public struct Deck: Sendable {
        public var number: Int
        public var rekordboxID: Int
        public var track: TrackMetadata
        public var playing: Bool
        /// Playhead when `since` was set.
        public var positionMs: Double
        public var since: Double
        public var pitch: Double
        public var onAir: Bool
        public var lastBeat = 0
        /// Loop region (ms) and whether the playhead is held in it.
        public var loopStartMs: Double?
        public var loopEndMs: Double?
        public var looping = false
        /// Where CUE returns to; a paused deck sitting here reports "paused at cue".
        public var cuePointMs: Double?
        /// Playing backwards.
        public var reverse = false
        /// Following the master's tempo (and beats, unless `bpmSyncOnly`).
        public var synced = false
        /// Synced but nudged: tempo only.
        public var bpmSyncOnly = false
        /// Jog mode: vinyl (true) or CDJ.
        public var vinyl = true
        /// Slip mode is on.
        public var slip = false
        public var masterTempo = false
        /// Key shift in semitones (−12…12).
        public var keyShift = 0
        /// Pitch fader position when something else moves the speed (nudge, sync, brake); nil = `pitch`.
        public var faderPitch: Double?
        /// A hand holds the jog of a playing deck: it reports "playing" but doesn't move.
        public var jogHeld = false
        /// CUE held while paused (cue play).
        public var cuePlaying = false

        public init(number: Int, rekordboxID: Int, track: TrackMetadata, playing: Bool = false, positionMs: Double = 0,
                    since: Double = 0, pitch: Double = 0, onAir: Bool = false) {
            self.number = number
            self.rekordboxID = rekordboxID
            self.track = track
            self.playing = playing
            self.positionMs = positionMs
            self.since = since
            self.pitch = pitch
            self.onAir = onAir
        }
    }

    public private(set) var decks: [Deck]
    /// Our master deck (0: none of ours).
    public var masterDeck: Int
    /// _M~h~_ of the master deck while it hands the role to another device.
    public var masterHandoffTo: Int?
    /// _Sync~n~_ every deck reports.
    public var syncNumber = 1
    /// Model name in status packets.
    public var playerName = "CDJ-SIM"

    /// Starts with the given decks instead of the two demo ones.
    public init(decks: [Deck], master: Int) {
        self.decks = decks
        masterDeck = master
    }

    public init(time: Double = 0) {
        decks = [
            Deck(number: 1, rekordboxID: 101, track: Self.makeTrack("Sim Acid Loop", "Foton", bpm: 128, seconds: 360),
                 playing: true, positionMs: 0, since: time, pitch: 0, onAir: true),
            Deck(number: 2, rekordboxID: 102, track: Self.makeTrack("Sim Warehouse", "Foton", bpm: 124, seconds: 420),
                 playing: false, positionMs: 0, since: time, pitch: 3.2, onAir: false),
        ]
        masterDeck = 1
    }

    /// A track with a regular beat grid, cues on phrase boundaries and a synthetic waveform.
    public static func makeTrack(_ title: String, _ artist: String, bpm: Double, seconds: Int) -> TrackMetadata {
        var t = TrackMetadata()
        t.title = title
        t.artist = artist
        t.album = "Simulador"
        t.durationSeconds = seconds
        t.bpm = bpm
        t.key = "8A"
        let beatMs = 60_000 / bpm
        let beats = Int(Double(seconds) * 1000 / beatMs)
        t.beatGrid = (0..<beats).map { BeatGridEntry(beatInBar: $0 % 4 + 1, bpm: bpm, timeMs: Int(Double($0) * beatMs)) }
        func beat(_ n: Int) -> Int { t.beatGrid[min(n - 1, t.beatGrid.count - 1)].timeMs }
        t.cues = [
            DJCue(hotCue: 0, isLoop: false, positionMs: 0, name: "Inicio"),
            DJCue(hotCue: 1, isLoop: false, positionMs: beat(65), name: "Build", color: [40, 120, 255]),
            DJCue(hotCue: 2, isLoop: false, positionMs: beat(129), name: "Drop", color: [255, 40, 40]),
            DJCue(hotCue: 3, isLoop: true, positionMs: beat(257), loopEndMs: beat(273), name: "Break", color: [40, 220, 90]),
        ]
        // 150 segments per second: kick-ish pulses, quieter in the break, louder after the drop.
        let segments = seconds * 150
        t.waveformDetail = (0..<segments).map { i in
            let ms = Double(i) * 1000 / 150
            let inBeat = ms.truncatingRemainder(dividingBy: beatMs) / beatMs
            let section = ms < Double(beat(129)) ? 0.6 : (ms > Double(beat(257)) && ms < Double(beat(273)) ? 0.3 : 1)
            let height = Int((8 + 20 * section * (1 - inBeat)).rounded())
            let whiteness = inBeat < 0.15 ? 6 : 2
            return UInt8(whiteness << 5 | min(height, 31))
        }
        // Phrase analysis like rekordbox's "high" mood: Intro, Up, Chorus, Down, Up, Chorus, Outro.
        let blocks: [(PhraseKind, String, Int)] = [(.intro, "Intro", 1), (.up, "Up", 65), (.chorus, "Chorus", 129),
                                                   (.down, "Down", 257), (.up, "Up", 289), (.chorus, "Chorus", 321),
                                                   (.outro, "Outro", 449)]
        let lastBeat = beats + 1
        t.structure = SongStructure(mood: .high, phrases: blocks.enumerated().compactMap { n, block in
            let start = block.2
            guard start < lastBeat else { return nil }
            let end = n + 1 < blocks.count ? min(blocks[n + 1].2, lastBeat) : lastBeat
            let fill = end - start >= 32 ? end - 8 : nil
            func at(_ b: Int) -> Int { b <= beats ? beat(b) : Int(Double(b - 1) * beatMs) }
            return SongPhrase(index: n + 1, kind: block.0, name: block.1, startBeat: start, endBeat: end, fillBeat: fill,
                              startMs: at(start), endMs: at(end), fillMs: fill.map(at))
        })
        // Color waveform: reddish kicks, bluer in the break.
        t.colorWaveform = t.waveformDetail.enumerated().map { i, byte in
            let height = UInt16(byte & 0x1F)
            let ms = i * 1000 / 150
            let inBreak = t.structure?.phrase(at: ms)?.kind == .down
            let (r, g, b): (UInt16, UInt16, UInt16) = inBreak ? (2, 3, 7) : (byte >> 5 > 4 ? (7, 3, 2) : (3, 5, 7))
            return r << 13 | g << 10 | b << 7 | height << 2
        }
        t.waveformPreview = (0..<400).map { col in
            let start = col * segments / 400, end = max(start + 1, (col + 1) * segments / 400)
            return t.waveformDetail[start..<min(end, segments)].map { $0 & 0x1F }.max() ?? 0
        }
        return t
    }

    func position(of deck: Deck, at time: Double) -> Double {
        guard deck.playing else { return deck.positionMs }
        let direction = deck.reverse ? -1.0 : 1.0
        var ms = deck.positionMs + (time - deck.since) * 1000 * (1 + deck.pitch / 100) * direction
        // An active loop sends the playhead back to its start every time it reaches the end (or the end, in reverse).
        if deck.looping, let start = deck.loopStartMs, let end = deck.loopEndMs, end > start {
            if !deck.reverse, deck.positionMs < end, ms >= end {
                ms = start + (ms - start).truncatingRemainder(dividingBy: end - start)
            } else if deck.reverse, deck.positionMs >= start, ms < start {
                ms = end - (start - ms).truncatingRemainder(dividingBy: end - start)
            }
        }
        return min(max(ms, 0), Double(deck.track.durationSeconds * 1000))
    }

    /// Sets the loop region and turns it on or off, keeping the playhead where it is.
    public mutating func setLoop(_ number: Int, startMs: Double?, endMs: Double?, active: Bool, at time: Double) {
        guard let i = decks.firstIndex(where: { $0.number == number }) else { return }
        decks[i].positionMs = position(of: decks[i], at: time)
        decks[i].since = time
        decks[i].loopStartMs = startMs
        decks[i].loopEndMs = endMs
        decks[i].looping = active && startMs != nil && endMs != nil
    }

    public mutating func setReverse(_ number: Int, _ reverse: Bool, at time: Double) {
        guard let i = decks.firstIndex(where: { $0.number == number }) else { return }
        decks[i].positionMs = position(of: decks[i], at: time)
        decks[i].since = time
        decks[i].reverse = reverse
    }

    /// Changes deck state that doesn't move the playhead (flags reported in status packets).
    public mutating func update(_ number: Int, _ change: (inout Deck) -> Void) {
        guard let i = decks.firstIndex(where: { $0.number == number }) else { return }
        change(&decks[i])
    }

    public mutating func setCuePoint(_ number: Int, _ ms: Double?) {
        guard let i = decks.firstIndex(where: { $0.number == number }) else { return }
        decks[i].cuePointMs = ms
    }

    /// Play state code as CDJs report it: 3 playing, 4 looping, 5 paused, 6 paused at the cue, 0x11 track ended.
    static func playState(_ d: Deck, at ms: Double) -> Int {
        let length = Double(d.track.durationSeconds * 1000)
        if length > 0, ms >= length - 1 { return 0x11 }
        if d.cuePlaying { return 7 }
        if d.jogHeld { return 3 }
        if d.playing { return d.looping ? 4 : 3 }
        if let cue = d.cuePointMs, abs(cue - ms) < 30 { return 6 }
        return 5
    }

    public mutating func setCues(_ number: Int, _ cues: [DJCue]) {
        guard let i = decks.firstIndex(where: { $0.number == number }) else { return }
        decks[i].track.cues = cues.sorted { ($0.positionMs, $0.hotCue) < ($1.positionMs, $1.hotCue) }
    }

    public mutating func setPlaying(_ number: Int, _ playing: Bool, at time: Double) {
        guard let i = decks.firstIndex(where: { $0.number == number }) else { return }
        decks[i].positionMs = position(of: decks[i], at: time)
        decks[i].since = time
        decks[i].playing = playing
        decks[i].onAir = playing || decks[i].onAir
    }

    public func positionMs(of number: Int, at time: Double) -> Double? {
        decks.first { $0.number == number }.map { position(of: $0, at: time) }
    }

    /// Keeps the playhead where it is and changes the speed from now on.
    public mutating func setPitch(_ number: Int, _ pitch: Double, at time: Double) {
        guard let i = decks.firstIndex(where: { $0.number == number }) else { return }
        decks[i].positionMs = position(of: decks[i], at: time)
        decks[i].since = time
        decks[i].pitch = pitch
    }

    public mutating func setOnAir(_ number: Int, _ onAir: Bool) {
        guard let i = decks.firstIndex(where: { $0.number == number }) else { return }
        decks[i].onAir = onAir
    }

    /// Loads a track, stopped at the start.
    public mutating func load(_ number: Int, track: TrackMetadata, rekordboxID: Int, at time: Double) {
        guard let i = decks.firstIndex(where: { $0.number == number }) else { return }
        decks[i].track = track
        decks[i].rekordboxID = rekordboxID
        decks[i].playing = false
        decks[i].positionMs = 0
        decks[i].since = time
        decks[i].lastBeat = 0
        decks[i].loopStartMs = nil
        decks[i].loopEndMs = nil
        decks[i].looping = false
    }

    public mutating func seek(_ number: Int, toMs ms: Int, at time: Double) {
        guard let i = decks.firstIndex(where: { $0.number == number }) else { return }
        decks[i].positionMs = Double(ms)
        decks[i].since = time
    }

    /// Packets the decks would send at `time`: status and precise position always, a beat packet when a beat starts
    /// (only for tracks with a beat grid, like real players).
    public mutating func packets(at time: Double) -> [DJLink.Packet] {
        var out: [DJLink.Packet] = []
        for i in decks.indices {
            let d = decks[i]
            out.append(.status(status(of: d, at: time)))
            let ms = position(of: d, at: time)
            let grid = d.track.beatGrid
            let bpm = grid.last { Double($0.timeMs) <= ms }?.bpm ?? d.track.bpm
            out.append(.position(DJLink.Position(device: d.number, trackLengthSeconds: d.track.durationSeconds,
                                                 positionMs: Int(ms), pitch: d.pitch,
                                                 effectiveBPM: bpm.map { $0 * (1 + d.pitch / 100) })))
            guard d.playing, !grid.isEmpty, let beatIndex = grid.lastIndex(where: { Double($0.timeMs) <= ms }) else { continue }
            let beatNumber = beatIndex + 1
            if beatNumber != d.lastBeat {
                decks[i].lastBeat = beatNumber
                let next = beatIndex + 1 < grid.count ? Double(grid[beatIndex + 1].timeMs) - ms : 0
                out.append(.beat(DJLink.Beat(device: d.number, bpm: grid[beatIndex].bpm, pitch: d.pitch,
                                             beatInBar: grid[beatIndex].beatInBar, nextBeatMs: Int(next / (1 + d.pitch / 100)))))
            }
        }
        return out
    }

    /// The status packet a deck sends at `time`.
    public func status(of d: Deck, at time: Double) -> DJLink.Status {
        let ms = position(of: d, at: time)
        let grid = d.track.beatGrid
        let beatIndex = grid.lastIndex { Double($0.timeMs) <= ms }
        // Without a beat grid the player knows neither the beat nor (reliably) the bar.
        let beat: Int? = grid.isEmpty ? nil : (beatIndex.map { $0 + 1 } ?? 0)
        let bpm = beatIndex.map { grid[$0].bpm } ?? d.track.bpm
        // Cue countdown in beats, to the next memory point within 64 bars.
        let nextCue = d.track.cues.filter { $0.hotCue == 0 && Double($0.positionMs) > ms + 1 }.map(\.positionMs).min()
        let beatsToCue = beat.flatMap { b in
            nextCue.flatMap { cue in grid.lastIndex { $0.timeMs <= cue }.map { $0 + 1 - b } }
        }.flatMap { $0 <= 256 ? $0 : nil }
        var s = DJLink.Status(
            device: d.number, name: playerName, trackSourcePlayer: d.number, trackSlot: 3, trackType: 1,
            rekordboxID: d.rekordboxID, playState: Self.playState(d, at: ms), isPlaying: d.playing || d.jogHeld,
            isMaster: d.number == masterDeck, isSynced: d.synced, isOnAir: d.onAir, pitch: d.pitch, bpm: bpm,
            beat: beat, beatInBar: beatIndex.map { grid[$0].beatInBar } ?? 0, beatsToCue: beatsToCue)
        s.syncNumber = syncNumber
        s.masterHandoffTo = d.number == masterDeck ? masterHandoffTo : nil
        s.isBpmOnlySynced = d.bpmSyncOnly
        s.faderPitch = d.faderPitch
        s.isReverse = d.reverse
        s.isVinyl = d.vinyl
        s.isSlipping = d.slip && d.looping
        s.isJogHeld = d.jogHeld
        s.masterTempo = d.masterTempo
        s.key = DJKey(name: d.track.key)?.atTempo(pitch: d.pitch, masterTempo: d.masterTempo)
        s.keyShiftCents = d.keyShift * 100
        if d.looping, let start = d.loopStartMs, let end = d.loopEndMs {
            s.loopStartMs = Int(start)
            s.loopEndMs = Int(end)
            let beatMs = bpm.map { 60_000 / $0 } ?? 0
            s.loopBeats = beatMs > 0 ? Int(((end - start) / beatMs + 0.02).rounded(.down)) : 0 // whole beats only
        }
        return s
    }

    /// Metadata the simulated players would serve over dbserver.
    public func metadata(for key: TrackKey) -> TrackMetadata? {
        decks.first { $0.number == key.player && $0.rekordboxID == key.rekordboxID }?.track
    }
}
