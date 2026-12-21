import Foundation

/// Block types of a song, as found by rekordbox phrase analysis, grouped for lighting.
public enum PhraseKind: String, Codable, CaseIterable, Sendable, CodingKeyRepresentable {
    case intro, verse, up, down, chorus, bridge, outro
    /// Not a block: the fill-in leading into the next block.
    case fill

    public var label: String {
        switch self {
        case .intro: "Intro"
        case .verse: "Verse"
        case .up: "Up (build)"
        case .down: "Down (break)"
        case .chorus: "Chorus (drop)"
        case .bridge: "Bridge"
        case .outro: "Outro"
        case .fill: "Fill"
        }
    }

    /// Display color (RGB 0…1), close to rekordbox's phrase colors.
    public var rgb: (Double, Double, Double) {
        switch self {
        case .intro: (0.35, 0.45, 0.95)
        case .verse: (0.3, 0.75, 0.85)
        case .up: (0.95, 0.75, 0.2)
        case .down: (0.45, 0.35, 0.8)
        case .chorus: (0.95, 0.3, 0.3)
        case .bridge: (0.4, 0.8, 0.45)
        case .outro: (0.55, 0.55, 0.6)
        case .fill: (1, 1, 1)
        }
    }
}

/// One block of the song.
public struct SongPhrase: Codable, Hashable, Sendable {
    /// 1-based position in the song, stable for a given analysis (used for per-track assignments).
    public var index: Int
    public var kind: PhraseKind
    /// Name as rekordbox shows it ("Verse 2", "Chorus"…).
    public var name: String
    public var startBeat: Int
    public var endBeat: Int
    /// Beat where the fill-in starts, if the phrase has one.
    public var fillBeat: Int?
    public var startMs: Int
    public var endMs: Int
    public var fillMs: Int?

    public var bars: Int { max(0, endBeat - startBeat) / 4 }
}

public struct SongStructure: Codable, Hashable, Sendable {
    public enum Mood: Int, Codable, Sendable { case high = 1, mid = 2, low = 3 }
    public var mood: Mood
    public var phrases: [SongPhrase]

    public init(mood: Mood, phrases: [SongPhrase]) {
        self.mood = mood
        self.phrases = phrases
    }

    /// Phrase playing at `ms`.
    public func phrase(at ms: Int) -> SongPhrase? {
        phrases.last { $0.startMs <= ms && ms < $0.endMs }
    }

    static let maskBase: [UInt8] = [0xCB, 0xE1, 0xEE, 0xFA, 0xE5, 0xEE, 0xAD, 0xEE, 0xE9,
                                    0xD2, 0xE9, 0xEB, 0xE1, 0xE9, 0xF3, 0xE8, 0xE9, 0xF4, 0xE1]

    /// Parses a PSSI tagged section (starting at its "PSSI" fourcc). Beat times come from the beat grid
    /// (or `bpm` when there is no grid). Newer rekordbox versions XOR-mask the body; that's undone here.
    public static func parse(_ tag: [UInt8], beatGrid: [BeatGridEntry], bpm: Double? = nil) -> SongStructure? {
        guard tag.count >= 0x20, Array(tag[0..<4]) == Array("PSSI".utf8) else { return nil }
        func be(_ b: [UInt8], _ o: Int, _ n: Int) -> Int {
            guard o + n <= b.count else { return 0 }
            return b[o..<o + n].reduce(0) { $0 << 8 | Int($1) }
        }
        let headerLength = be(tag, 4, 4)
        let tagLength = min(be(tag, 8, 4), tag.count)
        let entrySize = be(tag, 0x0C, 4)
        let count = be(tag, 0x10, 2)
        guard entrySize >= 0x18, headerLength >= 0x20, count > 0 else { return nil }

        var b = Array(tag.prefix(tagLength))
        guard b.count >= 0x1C else { return nil } // a corrupt length field: too short for the mood and end beat
        if !(1...3).contains(be(b, 0x12, 2)) {
            // Masked: every byte from 0x12 is XORed with (base[i] + count).
            for o in 0x12..<b.count {
                b[o] ^= maskBase[(o - 0x12) % maskBase.count] &+ UInt8(truncatingIfNeeded: count)
            }
        }
        guard let mood = Mood(rawValue: be(b, 0x12, 2)) else { return nil }
        let endBeat = be(b, 0x1A, 2)

        struct Raw { var index, beat, kind, fill, fillBeat: Int }
        var raws: [Raw] = []
        for i in 0..<count {
            let o = headerLength + i * entrySize
            guard o + 0x18 <= b.count else { break }
            raws.append(Raw(index: be(b, o, 2), beat: be(b, o + 2, 2), kind: be(b, o + 4, 2),
                            fill: Int(b[o + 0x15]), fillBeat: be(b, o + 0x16, 2)))
        }
        raws.sort { $0.beat < $1.beat }

        func ms(_ beat: Int) -> Int {
            if beat >= 1, beat <= beatGrid.count { return beatGrid[beat - 1].timeMs }
            if let last = beatGrid.last, beat > beatGrid.count {
                return last.timeMs + Int(Double(beat - beatGrid.count) * 60_000 / max(last.bpm, 1))
            }
            return Int(Double(max(beat - 1, 0)) * 60_000 / max(bpm ?? 120, 1))
        }

        let phrases = raws.enumerated().map { n, r -> SongPhrase in
            let next = n + 1 < raws.count ? raws[n + 1].beat : max(endBeat, r.beat + 4)
            let (kind, name) = classify(mood: mood, kind: r.kind)
            let fill = r.fill != 0 && r.fillBeat > r.beat ? r.fillBeat : nil
            return SongPhrase(index: r.index, kind: kind, name: name, startBeat: r.beat, endBeat: next, fillBeat: fill,
                              startMs: ms(r.beat), endMs: ms(next), fillMs: fill.map(ms))
        }
        return SongStructure(mood: mood, phrases: phrases)
    }

    /// Phrase ids per mood (dysentery / Kaitai rekordbox_anlz).
    static func classify(mood: Mood, kind: Int) -> (PhraseKind, String) {
        switch mood {
        case .high:
            switch kind {
            case 1: return (.intro, "Intro")
            case 2: return (.up, "Up")
            case 3: return (.down, "Down")
            case 5: return (.chorus, "Chorus")
            case 6: return (.outro, "Outro")
            default: return (.verse, "Bloque \(kind)")
            }
        case .mid:
            switch kind {
            case 1: return (.intro, "Intro")
            case 2...7: return (.verse, "Verse \(kind - 1)")
            case 8: return (.bridge, "Bridge")
            case 9: return (.chorus, "Chorus")
            case 10: return (.outro, "Outro")
            default: return (.verse, "Bloque \(kind)")
            }
        case .low:
            switch kind {
            case 1: return (.intro, "Intro")
            case 2...4: return (.verse, "Verse 1")
            case 5...7: return (.verse, "Verse 2")
            case 8: return (.bridge, "Bridge")
            case 9: return (.chorus, "Chorus")
            case 10: return (.outro, "Outro")
            default: return (.verse, "Bloque \(kind)")
            }
        }
    }
}

/// A global rule: whenever a block of this kind starts (or a fill starts), run a command.
public struct PhraseRule: Codable, Hashable, Identifiable, Sendable {
    public var kind: PhraseKind
    public var command: String
    public var enabled = true
    public var id: PhraseKind { kind }

    public init(kind: PhraseKind, command: String = "", enabled: Bool = true) {
        self.kind = kind
        self.command = command
        self.enabled = enabled
    }
}

/// What to run when a block starts: the track's own assignment wins over the rule for its kind.
public struct PhraseEvent: Equatable, Sendable {
    public var phrase: SongPhrase
    public var isFill: Bool
    public var command: String
}

/// Detects entering blocks (and fills) while the track plays forward; seeks and jumps don't fire.
public struct PhraseTracker: Sendable {
    private var trackKey: TrackKey?
    private var lastMs: Int?

    public init() {}

    public mutating func update(key: TrackKey?, structure: SongStructure?, positionMs: Int?,
                                rules: [PhraseRule], assignments: [Int: String]) -> [PhraseEvent] {
        defer {
            trackKey = key
            lastMs = positionMs
        }
        guard let key, key == trackKey, let structure, let now = positionMs, let last = lastMs,
              now > last, now - last <= TriggerTracker.maxStepMs else { return [] }
        var events: [PhraseEvent] = []
        for phrase in structure.phrases {
            if phrase.startMs > last && phrase.startMs <= now {
                let command = assignments[phrase.index]
                    ?? rules.first { $0.kind == phrase.kind && $0.enabled }?.command ?? ""
                if !command.trimmingCharacters(in: .whitespaces).isEmpty {
                    events.append(PhraseEvent(phrase: phrase, isFill: false, command: command))
                }
            }
            if let fill = phrase.fillMs, fill > last && fill <= now,
               let rule = rules.first(where: { $0.kind == .fill && $0.enabled }),
               !rule.command.trimmingCharacters(in: .whitespaces).isEmpty {
                events.append(PhraseEvent(phrase: phrase, isFill: true, command: rule.command))
            }
        }
        return events
    }

    public mutating func reset() {
        trackKey = nil
        lastMs = nil
    }
}
