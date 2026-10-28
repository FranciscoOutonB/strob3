import Foundation

// Building Pro DJ Link packets, the inverse of `DJLink.parse`, so Foton's tools can pose as players.

extension DJLink {
    static func put(_ value: Int, _ size: Int, into b: inout [UInt8], at offset: Int) {
        for i in 0..<size { b[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * (size - 1 - i))) }
    }

    static func header(type: UInt8, name: String, length: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: length)
        b.replaceSubrange(0..<10, with: magic)
        b[0x0A] = type
        let n = Array(name.utf8.prefix(20))
        b.replaceSubrange(0x0B..<0x0B + n.count, with: n)
        return b
    }

    /// Pitch percent → 0x100000-centred field.
    static func pitchRaw(_ percent: Double) -> Int {
        Int(((percent / 100 + 1) * Double(0x100000)).rounded())
    }

    /// The datagram for a packet, laid out as a CDJ-3000 sends it.
    public static func encode(_ packet: Packet, name: String = "CDJ-3000") -> [UInt8] {
        switch packet {
        case .announcement(let a):
            let ip = a.ip.split(separator: ".").compactMap { UInt8($0) }
            return keepAlive(name: a.name, device: a.number, mac: [], ip: ip)
        case .beat(let beat):
            var b = header(type: 0x28, name: name, length: 0x60)
            b[0x1F] = 0x01
            b[0x21] = UInt8(beat.device)
            put(0x3C, 2, into: &b, at: 0x22)
            // Next beat, 2nd beat, next bar, 4th beat, 2nd bar, 8th beat.
            let beatMs = beat.bpm > 0 ? 60_000 / beat.effectiveBPM : 500
            let toBar = Double(4 - beat.beatInBar) * beatMs + Double(beat.nextBeatMs)
            let times = [Double(beat.nextBeatMs), Double(beat.nextBeatMs) + beatMs, toBar,
                         Double(beat.nextBeatMs) + 3 * beatMs, toBar + 4 * beatMs, Double(beat.nextBeatMs) + 7 * beatMs]
            for (i, t) in times.enumerated() { put(Int(t), 4, into: &b, at: 0x24 + i * 4) }
            for i in 0x3C..<0x54 { b[i] = 0xFF }
            put(pitchRaw(beat.pitch), 4, into: &b, at: 0x54)
            put(Int((beat.bpm * 100).rounded()), 2, into: &b, at: 0x5A)
            b[0x5C] = UInt8(beat.beatInBar)
            b[0x5F] = UInt8(beat.device)
            return b
        case .position(let p):
            var b = header(type: 0x0B, name: name, length: 0x3C)
            b[0x1F] = 0x02
            b[0x21] = UInt8(p.device)
            put(0x18, 2, into: &b, at: 0x22)
            put(p.trackLengthSeconds, 4, into: &b, at: 0x24)
            put(p.positionMs, 4, into: &b, at: 0x28)
            put(Int((p.pitch * 100).rounded()), 4, into: &b, at: 0x2C)
            put(p.effectiveBPM.map { Int(($0 * 10).rounded()) } ?? 0xFFFF_FFFF, 4, into: &b, at: 0x38)
            return b
        case .status(let s):
            var b = header(type: 0x0A, name: name.isEmpty ? s.name : name, length: 0x200)
            b[0x1F] = 0x01
            b[0x20] = 0x06
            b[0x21] = UInt8(s.device)
            put(0x200 - 0x24, 2, into: &b, at: 0x22)
            b[0x24] = UInt8(s.device)
            b[0x27] = s.hasTrack ? 1 : 0
            b[0x28] = UInt8(s.trackSourcePlayer)
            b[0x29] = UInt8(s.trackSlot)
            b[0x2A] = UInt8(s.trackType)
            put(s.rekordboxID, 4, into: &b, at: 0x2C)
            b[0x7B] = UInt8(s.playState)
            b[0x89] = 0x84 | (s.isPlaying ? 0x40 : 0) | (s.isMaster ? 0x20 : 0) | (s.isSynced ? 0x10 : 0) | (s.isOnAir ? 0x08 : 0)
            b[0x8B] = s.isPlaying ? 0xFA : 0xFE
            let pitch = pitchRaw(s.pitch)
            for offset in [0x8C, 0x98, 0xC0, 0xC4] { put(pitch, 4, into: &b, at: offset) }
            put(0x8000, 2, into: &b, at: 0x90)
            put(s.bpm.map { Int(($0 * 100).rounded()) } ?? 0xFFFF, 2, into: &b, at: 0x92)
            b[0x9D] = s.isPlaying ? 0x09 : 0x01
            b[0x9E] = s.isMaster ? 0x01 : 0x00
            b[0x9F] = 0xFF
            put(s.beat ?? 0xFFFF_FFFF, 4, into: &b, at: 0xA0)
            put(s.barsToCue ?? 0x01FF, 2, into: &b, at: 0xA4)
            b[0xA6] = UInt8(s.beatInBar)
            return b
        }
    }
}

// MARK: - dbserver responses

/// Builds the blobs and menu items a player's dbserver returns, the inverse of `DBParse`.
public enum DBEncode {
    static func le(_ v: Int, _ size: Int) -> [UInt8] {
        (0..<size).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }
    }

    static func be(_ v: Int, _ size: Int) -> [UInt8] {
        (0..<size).reversed().map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }
    }

    /// Menu item (0x4101) for a metadata field.
    public static func menuItem(transaction: UInt32, type: Int, label: String, value: Int = 0) -> DBMessage {
        DBMessage(transaction: transaction, type: 0x4101, arguments: [
            .number4(0), .number4(UInt32(truncatingIfNeeded: value)), .number4(UInt32(label.utf16.count * 2 + 2)),
            .string(label), .number4(2), .string(""), .number4(UInt32(type)), .number4(0),
            .number4(0), .number4(0), .number4(0), .number4(0),
        ])
    }

    /// The metadata menu of a track, in the order rekordbox sends it.
    public static func metadataItems(_ t: TrackMetadata, id: Int, transaction: UInt32) -> [DBMessage] {
        [
            menuItem(transaction: transaction, type: 0x0004, label: t.title, value: id),
            menuItem(transaction: transaction, type: 0x0007, label: t.artist),
            menuItem(transaction: transaction, type: 0x0002, label: t.album),
            menuItem(transaction: transaction, type: 0x000B, label: "", value: t.durationSeconds),
            menuItem(transaction: transaction, type: 0x000D, label: "", value: Int(((t.bpm ?? 0) * 100).rounded())),
            menuItem(transaction: transaction, type: 0x000F, label: t.key),
        ]
    }

    public static func beatGrid(_ grid: [BeatGridEntry]) -> [UInt8] {
        [UInt8](repeating: 0, count: 20) + grid.flatMap { e in
            le(e.beatInBar, 2) + le(Int((e.bpm * 100).rounded()), 2) + le(e.timeMs, 4) + [UInt8](repeating: 0, count: 8)
        }
    }

    /// Extended (nxs2) cue entries with names and colors.
    public static func extendedCues(_ cues: [DJCue]) -> [UInt8] {
        cues.flatMap { c -> [UInt8] in
            let name = Array(c.name.utf16) + [0]
            let commentBytes = name.count * 2
            let size = 0x4E + commentBytes + 0x0A
            var e = [UInt8](repeating: 0, count: size)
            e.replaceSubrange(0..<4, with: le(size, 4))
            e[4] = UInt8(c.hotCue)
            e[6] = c.isLoop ? 2 : 1
            e.replaceSubrange(12..<16, with: le(c.positionMs, 4))
            e.replaceSubrange(16..<20, with: le(c.loopEndMs ?? 0xFFFF_FFFF, 4))
            e.replaceSubrange(0x48..<0x4A, with: le(commentBytes, 2))
            e.replaceSubrange(0x4A..<0x4A + commentBytes, with: name.flatMap { le(Int($0), 2) })
            if let rgb = c.color, rgb.count == 3 {
                let o = commentBytes + 0x4E
                e[o] = 0x01
                e.replaceSubrange(o + 1..<o + 4, with: rgb)
            }
            return e
        }
    }

    /// Original cue list: 36-byte entries with positions in half-frames.
    public static func originalCues(_ cues: [DJCue]) -> [UInt8] {
        cues.flatMap { c -> [UInt8] in
            var e = [UInt8](repeating: 0, count: 36)
            e[0] = c.isLoop ? 1 : 0
            e[1] = 1
            e[2] = UInt8(c.hotCue)
            e.replaceSubrange(12..<16, with: le(c.positionMs * 150 / 1000, 4))
            e.replaceSubrange(16..<20, with: le((c.loopEndMs ?? 0) * 150 / 1000, 4))
            return e
        }
    }

    public static func waveformPreview(_ heights: [UInt8]) -> [UInt8] {
        (0..<400).flatMap { i -> [UInt8] in [(heights[safe: i] ?? 0) & 0x1F, 0x05] }
    }

    public static func waveformDetail(_ detail: [UInt8]) -> [UInt8] {
        [UInt8](repeating: 0, count: 19) + detail
    }

    /// PWV5 tagged section (color detail).
    public static func colorWaveformTag(_ entries: [UInt16]) -> [UInt8] {
        let header = 0x18
        return Array("PWV5".utf8) + be(header, 4) + be(header + entries.count * 2, 4) + be(2, 4) + be(entries.count, 4)
            + be(0x0096_0305, 4) + entries.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    }

    /// Unmasked PSSI tagged section (song structure).
    public static func structureTag(_ s: SongStructure) -> [UInt8] {
        let header = 0x20, entrySize = 0x18
        var b = Array("PSSI".utf8) + be(header, 4) + be(header + s.phrases.count * entrySize, 4) + be(entrySize, 4)
        b += be(s.phrases.count, 2) + be(s.mood.rawValue, 2) + [UInt8](repeating: 0, count: 6)
        b += be(s.phrases.last?.endBeat ?? 0, 2) + [UInt8](repeating: 0, count: header - 0x1C)
        for p in s.phrases {
            var e = [UInt8](repeating: 0, count: entrySize)
            e.replaceSubrange(0..<2, with: be(p.index, 2))
            e.replaceSubrange(2..<4, with: be(p.startBeat, 2))
            e.replaceSubrange(4..<6, with: be(phraseID(p.kind, mood: s.mood), 2))
            if let fill = p.fillBeat {
                e[0x15] = 1
                e.replaceSubrange(0x16..<0x18, with: be(fill, 2))
            }
            b += e
        }
        return b
    }

    /// rekordbox phrase id for a block kind (inverse of `SongStructure.classify`).
    static func phraseID(_ kind: PhraseKind, mood: SongStructure.Mood) -> Int {
        switch (mood, kind) {
        case (.high, .intro): 1
        case (.high, .up): 2
        case (.high, .down): 3
        case (.high, .chorus): 5
        case (.high, .outro): 6
        case (.high, _): 4
        case (_, .intro): 1
        case (_, .bridge): 8
        case (_, .chorus): 9
        case (_, .outro): 10
        default: 2
        }
    }
}
