import Foundation

/// rekordbox analysis files (ANLZ0000.DAT / .EXT): tagged sections after a "PMAI" header, big-endian.
/// Layouts from the Kaitai Struct description in Deep Symmetry's crate-digger.
public enum ANLZ {
    /// Every tagged section, in file order, as (fourcc, bytes starting at the fourcc).
    public static func sections(_ b: [UInt8]) -> [(tag: String, bytes: [UInt8])] {
        guard b.count >= 12, Array(b[0..<4]) == Array("PMAI".utf8) else { return [] }
        var o = be(b, 4, 4)
        var out: [(String, [UInt8])] = []
        while o + 12 <= b.count {
            let tag = String(decoding: b[o..<o + 4], as: UTF8.self)
            let length = be(b, o + 8, 4)
            guard length >= 12, o + length <= b.count else { break }
            out.append((tag, Array(b[o..<o + length])))
            o += length
        }
        return out
    }

    static func be(_ b: [UInt8], _ offset: Int, _ size: Int) -> Int {
        guard offset >= 0, offset + size <= b.count else { return 0 }
        return b[offset..<offset + size].reduce(0) { $0 << 8 | Int($1) }
    }

    static func headerLength(_ s: [UInt8]) -> Int { be(s, 4, 4) }

    /// PPTH: path of the audio file (absolute on the computer, from the drive root on a USB export).
    public static func path(_ s: [UInt8]) -> String? {
        let start = headerLength(s), length = be(s, 12, 4)
        guard start + length <= s.count, length >= 2 else { return nil }
        let bytes = s[start..<start + length]
        var units = stride(from: bytes.startIndex, to: bytes.endIndex - 1, by: 2).map { UInt16(s[$0]) << 8 | UInt16(s[$0 + 1]) }
        while units.last == 0 { units.removeLast() }
        return String(decoding: units, as: UTF16.self)
    }

    /// PQTZ: beat number in bar, tempo ×100, time in ms.
    public static func beatGrid(_ s: [UInt8]) -> [BeatGridEntry] {
        let start = headerLength(s)
        let count = min(be(s, 20, 4), max(s.count - start, 0) / 8)
        return (0..<count).compactMap { i in
            let o = start + i * 8
            guard o + 8 <= s.count else { return nil }
            return BeatGridEntry(beatInBar: be(s, o, 2), bpm: Double(be(s, o + 2, 2)) / 100, timeMs: be(s, o + 4, 4))
        }
    }

    /// PCOB: memory points or hot cues (no names or colors).
    public static func cues(pcob s: [UInt8]) -> [DJCue] {
        let count = be(s, 18, 2)
        var o = headerLength(s)
        var out: [DJCue] = []
        for _ in 0..<count {
            guard o + 40 <= s.count, String(decoding: s[o..<o + 4], as: UTF8.self) == "PCPT" else { break }
            let length = be(s, o + 8, 4)
            let hot = be(s, o + 12, 4), type = s[o + 28]
            let time = be(s, o + 32, 4), loop = be(s, o + 36, 4)
            if time != 0xFFFF_FFFF {
                out.append(DJCue(hotCue: hot, isLoop: type == 2, positionMs: time,
                                 loopEndMs: type == 2 && loop != 0xFFFF_FFFF ? loop : nil))
            }
            guard length > 0 else { break }
            o += length
        }
        return out
    }

    /// PCO2: cues with comments and colors (nxs2 and later).
    public static func cues(pco2 s: [UInt8]) -> [DJCue] {
        let count = be(s, 16, 2)
        var o = headerLength(s)
        var out: [DJCue] = []
        for _ in 0..<count {
            guard o + 40 <= s.count, String(decoding: s[o..<o + 4], as: UTF8.self) == "PCP2" else { break }
            let length = be(s, o + 8, 4)
            let hot = be(s, o + 12, 4), type = s[o + 16]
            let time = be(s, o + 20, 4), loop = be(s, o + 24, 4)
            var name = ""
            var color: [UInt8]?
            if length > 43 {
                let commentBytes = be(s, o + 40, 4)
                let start = o + 44, end = min(start + commentBytes, s.count)
                if commentBytes >= 2, start < end {
                    var units = stride(from: start, to: end - 1, by: 2).map { UInt16(s[$0]) << 8 | UInt16(s[$0 + 1]) }
                    while units.last == 0 { units.removeLast() }
                    name = String(decoding: units, as: UTF16.self)
                }
                let c = start + commentBytes
                if c + 4 <= min(o + length, s.count), s[c] != 0 { color = [s[c + 1], s[c + 2], s[c + 3]] }
            }
            out.append(DJCue(hotCue: hot, isLoop: type == 2, positionMs: time,
                             loopEndMs: type == 2 && loop != 0xFFFF_FFFF ? loop : nil, name: name, color: color))
            guard length > 0 else { break }
            o += length
        }
        return out
    }

    /// PWAV: 400 preview columns (low 5 bits height).
    public static func preview(_ s: [UInt8]) -> [UInt8] {
        let start = headerLength(s), length = be(s, 12, 4)
        guard start + length <= s.count else { return [] }
        return s[start..<start + length].map { $0 & 0x1F }
    }

    /// PWV3: one byte per half-frame (height + whiteness), same as the dbserver detail.
    public static func detail(_ s: [UInt8]) -> [UInt8] {
        let start = headerLength(s), count = be(s, 16, 4)
        guard start + count <= s.count else { return [] }
        return Array(s[start..<start + count])
    }

    /// Fills a track from its DAT and (optional) EXT files: beat grid, cues, waveforms and song structure.
    /// Title, artist and key come from the audio file's tags.
    public static func load(dat: [UInt8], ext: [UInt8]?, into t: inout TrackMetadata) {
        var pssi: [UInt8]?
        for (tag, s) in sections(ext ?? []) where tag == "PSSI" { pssi = s }
        var copy = t
        copy.structure = nil
        applyWithoutStructure(dat: dat, ext: ext, into: &copy)
        if let pssi { copy.structure = SongStructure.parse(pssi, beatGrid: copy.beatGrid, bpm: copy.bpm) }
        t = copy
    }

    static func applyWithoutStructure(dat: [UInt8], ext: [UInt8]?, into t: inout TrackMetadata) {
        var hot: [DJCue] = [], memory: [DJCue] = [], extended: [DJCue] = []
        for (tag, s) in sections(dat) + sections(ext ?? []) {
            switch tag {
            case "PQTZ" where t.beatGrid.isEmpty: t.beatGrid = beatGrid(s)
            case "PCOB":
                let list = cues(pcob: s)
                if be(s, 12, 4) == 1 { hot += list } else { memory += list }
            case "PCO2": extended += cues(pco2: s)
            case "PWAV" where t.waveformPreview.isEmpty: t.waveformPreview = preview(s)
            case "PWV3" where t.waveformDetail.isEmpty: t.waveformDetail = detail(s)
            case "PWV5" where t.colorWaveform.isEmpty: t.colorWaveform = DBParse.colorWaveform(s)
            default: break
            }
        }
        t.cues = (extended.isEmpty ? memory + hot : extended).sorted { ($0.positionMs, $0.hotCue) < ($1.positionMs, $1.hotCue) }
        if t.bpm == nil, let first = t.beatGrid.first { t.bpm = first.bpm }
    }
}

/// A track rekordbox analysed: its audio file and analysis files.
public struct AnalyzedTrack: Hashable, Identifiable, Sendable {
    public var audio: URL
    public var dat: URL
    public var ext: URL?
    /// What the USB database says about the track (title, artist, key…), when there is one.
    public var info: RekordboxPDB.Track?
    /// Cover image file, when the export has one.
    public var artwork: URL?
    /// The audio file (and its analysis) were on disk when the library was read.
    public var available = true
    public var id: String { audio.path }

    public init(audio: URL, dat: URL, ext: URL? = nil, info: RekordboxPDB.Track? = nil) {
        self.audio = audio
        self.dat = dat
        self.ext = ext
        self.info = info
    }

    public var title: String { info?.title.nonEmpty ?? audio.deletingPathExtension().lastPathComponent }
    public var artist: String { info?.artist ?? "" }

    /// The database id, or a stable id from the path, for status packets and dbserver lookups.
    public var rekordboxID: Int {
        if let id = info?.id, id > 0 { return id }
        var h: UInt32 = 2_166_136_261
        for b in audio.path.utf8 { h = (h ^ UInt32(b)) &* 16_777_619 }
        return Int(h & 0x7FFF_FFFF) | 1
    }

    /// Fills beat grid, cues, waveforms and structure from the analysis files.
    public func metadata() -> TrackMetadata {
        var t = TrackMetadata()
        t.title = title
        if let info {
            t.artist = info.artist
            t.album = info.album
            t.key = info.key
            t.durationSeconds = info.durationSeconds
            if info.bpm > 0 { t.bpm = info.bpm }
        }
        if let artwork, let data = try? Data(contentsOf: artwork) {
            t.artwork = data
            t.artworkID = rekordboxID
        }
        guard let dat = try? [UInt8](Data(contentsOf: dat)) else { return t }
        let ext = self.ext.flatMap { try? [UInt8](Data(contentsOf: $0)) }
        ANLZ.load(dat: dat, ext: ext, into: &t)
        return t
    }
}

public enum RekordboxLibrary {
    public struct Contents: Sendable {
        public var tracks: [AnalyzedTrack] = []
        public var playlists: [RekordboxPDB.Playlist] = []
        /// True when titles and playlists came from export.pdb.
        public var fromDatabase = false
    }

    /// A USB export with its database (tracks, playlists), or any analysis folder without one.
    public static func load(_ folder: URL) -> Contents {
        let fm = FileManager.default
        for root in [folder, folder.deletingLastPathComponent()] {
            let pdb = root.appendingPathComponent("PIONEER/rekordbox/export.pdb")
            guard fm.fileExists(atPath: pdb.path), let data = try? Data(contentsOf: pdb),
                  let db = try? RekordboxPDB(data: data) else { continue }
            let tracks = db.tracks.values.compactMap { t -> AnalyzedTrack? in
                guard !t.filePath.isEmpty else { return nil }
                let audio = root.appendingPathComponent(t.filePath)
                let dat = root.appendingPathComponent(t.analyzePath)
                let ext = dat.deletingPathExtension().appendingPathExtension("EXT")
                var track = AnalyzedTrack(audio: audio, dat: dat, ext: fm.fileExists(atPath: ext.path) ? ext : nil, info: t)
                // Listed even when the file is gone (shown with a "?"), so the playlists stay complete.
                track.available = fm.fileExists(atPath: audio.path) && fm.fileExists(atPath: dat.path)
                if !t.artworkPath.isEmpty {
                    // The database lists the small thumbnail; exports also carry a larger "_m" version.
                    let small = root.appendingPathComponent(t.artworkPath)
                    let large = small.deletingPathExtension().path + "_m." + small.pathExtension
                    track.artwork = fm.fileExists(atPath: large) ? URL(fileURLWithPath: large) : small
                }
                return track
            }
            .sorted { ($0.artist.lowercased(), $0.title.lowercased()) < ($1.artist.lowercased(), $1.title.lowercased()) }
            return Contents(tracks: tracks, playlists: db.playlists, fromDatabase: true)
        }
        return Contents(tracks: scan(folder))
    }

    /// rekordbox's own analysis folder on this Mac.
    public static var localAnalysisFolder: URL {
        #if os(macOS)
        let home = FileManager.default.homeDirectoryForCurrentUser
        #else
        let home = URL(fileURLWithPath: NSHomeDirectory())
        #endif
        return home.appendingPathComponent("Library/Pioneer/rekordbox/share/PIONEER/USBANLZ", isDirectory: true)
    }

    /// Finds analysed tracks under `folder`: a USB export (its root or PIONEER folder), a USBANLZ folder,
    /// or rekordbox's local share folder. Audio paths are resolved as absolute, or from the drive root.
    public static func scan(_ folder: URL) -> [AnalyzedTrack] {
        let fm = FileManager.default
        var anlz = folder
        for candidate in ["PIONEER/USBANLZ", "USBANLZ", "share/PIONEER/USBANLZ"] {
            let url = folder.appendingPathComponent(candidate, isDirectory: true)
            if fm.fileExists(atPath: url.path) { anlz = url; break }
        }
        // The drive root holds the PIONEER folder; USB paths start from there.
        let root = anlz.deletingLastPathComponent().deletingLastPathComponent()
        guard let walker = fm.enumerator(at: anlz, includingPropertiesForKeys: nil) else { return [] }
        var tracks: [AnalyzedTrack] = []
        var seen = Set<String>()
        for case let url as URL in walker where url.lastPathComponent.uppercased() == "ANLZ0000.DAT" {
            guard let data = try? Data(contentsOf: url),
                  let ppth = ANLZ.sections([UInt8](data)).first(where: { $0.tag == "PPTH" }),
                  let path = ANLZ.path(ppth.bytes), !path.isEmpty else { continue }
            let absolute = URL(fileURLWithPath: path)
            let audio = fm.fileExists(atPath: absolute.path) ? absolute : root.appendingPathComponent(path)
            guard fm.fileExists(atPath: audio.path), seen.insert(audio.path).inserted else { continue }
            let ext = url.deletingPathExtension().appendingPathExtension("EXT")
            tracks.append(AnalyzedTrack(audio: audio, dat: url, ext: fm.fileExists(atPath: ext.path) ? ext : nil))
        }
        return tracks.sorted { $0.audio.lastPathComponent.localizedStandardCompare($1.audio.lastPathComponent) == .orderedAscending }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
