import Foundation

/// rekordbox's USB database (PIONEER/rekordbox/export.pdb, "DeviceSQL"): tracks, artists, albums, keys,
/// genres and the playlist tree. Little-endian pages; layout from Deep Symmetry's crate-digger.
/// Unencrypted by design. Never add support for the SQLCipher-encrypted master.db or exportLibrary.db
/// ("Device Library Plus") without legal advice first: see LEGAL.md.
public struct RekordboxPDB: Sendable {
    public struct Track: Hashable, Sendable {
        public var id: Int
        public var title: String
        public var artist: String
        public var album: String
        public var genre: String
        public var key: String
        public var bpm: Double
        public var durationSeconds: Int
        /// From the drive root: "/Contents/Artist/Album/track.mp3".
        public var filePath: String
        /// From the drive root: "/PIONEER/USBANLZ/P016/0000A1B2/ANLZ0000.DAT".
        public var analyzePath: String
        /// From the drive root: "/PIONEER/Artwork/00001/a1.jpg", empty if none.
        public var artworkPath = ""
    }

    public struct Playlist: Hashable, Sendable, Identifiable {
        public var id: Int
        public var parentID: Int
        public var name: String
        public var isFolder: Bool
        public var sortOrder: Int
        /// Track ids in playlist order.
        public var trackIDs: [Int]
    }

    public var tracks: [Int: Track] = [:]
    public var playlists: [Playlist] = []

    enum Table: Int {
        case tracks = 0, genres = 1, artists = 2, albums = 3, keys = 5, playlistTree = 7, playlistEntries = 8, artwork = 13
    }

    public init(data: Data) throws {
        let b = [UInt8](data)
        let pageSize = Self.u32(b, 4), tableCount = Self.u32(b, 8)
        guard (512...65_536).contains(pageSize), tableCount > 0, tableCount < 64, b.count >= 28 + tableCount * 16 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var tables: [Int: (first: Int, last: Int)] = [:]
        for i in 0..<tableCount {
            let o = 28 + i * 16
            tables[Self.u32(b, o)] = (Self.u32(b, o + 8), Self.u32(b, o + 12))
        }
        func rows(_ table: Table) -> [Int] {
            guard let t = tables[table.rawValue] else { return [] }
            return Self.rows(b, pageSize: pageSize, first: t.first, last: t.last)
        }

        var artists: [Int: String] = [:], albums: [Int: String] = [:], keys: [Int: String] = [:], genres: [Int: String] = [:]
        for r in rows(.artists) {
            let subtype = Self.u16(b, r)
            let ofs = subtype == 0x64 ? Self.u16(b, r + 10) : Int(b[safe: r + 9] ?? 0)
            artists[Self.u32(b, r + 4)] = Self.string(b, r + ofs)
        }
        for r in rows(.albums) {
            let subtype = Self.u16(b, r)
            let ofs = subtype == 0x84 ? Self.u16(b, r + 22) : Int(b[safe: r + 21] ?? 0)
            albums[Self.u32(b, r + 12)] = Self.string(b, r + ofs)
        }
        for r in rows(.keys) { keys[Self.u32(b, r)] = Self.string(b, r + 8) }
        for r in rows(.genres) { genres[Self.u32(b, r)] = Self.string(b, r + 4) }
        var artwork: [Int: String] = [:]
        for r in rows(.artwork) { artwork[Self.u32(b, r)] = Self.string(b, r + 4) }

        for r in rows(.tracks) {
            func text(_ n: Int) -> String { Self.string(b, r + Self.u16(b, r + 94 + n * 2)) }
            let id = Self.u32(b, r + 72)
            tracks[id] = Track(
                id: id, title: text(17), artist: artists[Self.u32(b, r + 68)] ?? "", album: albums[Self.u32(b, r + 64)] ?? "",
                genre: genres[Self.u32(b, r + 60)] ?? "", key: keys[Self.u32(b, r + 32)] ?? "",
                bpm: Double(Self.u32(b, r + 56)) / 100, durationSeconds: Self.u16(b, r + 84),
                filePath: text(20), analyzePath: text(14), artworkPath: artwork[Self.u32(b, r + 28)] ?? "")
        }

        var entries: [Int: [(index: Int, track: Int)]] = [:]
        for r in rows(.playlistEntries) {
            entries[Self.u32(b, r + 8), default: []].append((Self.u32(b, r), Self.u32(b, r + 4)))
        }
        playlists = rows(.playlistTree).map { r in
            let id = Self.u32(b, r + 12)
            return Playlist(id: id, parentID: Self.u32(b, r), name: Self.string(b, r + 20), isFolder: Self.u32(b, r + 16) != 0,
                            sortOrder: Self.u32(b, r + 8),
                            trackIDs: (entries[id] ?? []).sorted { $0.index < $1.index }.map(\.track))
        }
        .sorted { ($0.parentID, $0.sortOrder) < ($1.parentID, $1.sortOrder) }
    }

    /// Offsets of every present row in a table's pages.
    static func rows(_ b: [UInt8], pageSize: Int, first: Int, last: Int) -> [Int] {
        var out: [Int] = []
        var page = first
        var visited = Set<Int>()
        while visited.insert(page).inserted {
            let (p, overflow) = page.multipliedReportingOverflow(by: pageSize)
            guard !overflow, p >= 0 else { break }
            guard p + pageSize <= b.count else { break }
            let flags = b[p + 0x1B]
            if flags & 0x40 == 0 { // data page (not an index page)
                let small = Int(b[p + 0x18]), large = u16(b, p + 0x22)
                let count = large > small && large != 0x1FFF ? large : small
                let heap = p + 0x28
                for group in 0..<((count + 15) / 16) {
                    let base = p + pageSize - group * 0x24
                    let present = u16(b, base - 4)
                    for k in 0..<16 where present >> k & 1 == 1 {
                        out.append(heap + u16(b, base - 6 - 2 * k))
                    }
                }
            }
            if page == last { break }
            page = u32(b, p + 12)
        }
        return out
    }

    /// DeviceSQL string: short ASCII (odd kind byte), long ASCII (0x40) or long UTF-16LE (0x90).
    static func string(_ b: [UInt8], _ o: Int) -> String {
        guard o >= 0, o < b.count else { return "" }
        let kind = b[o]
        if kind & 1 == 1 {
            let length = Int(kind >> 1) - 1
            guard length > 0, o + 1 + length <= b.count else { return "" }
            return String(decoding: b[o + 1..<o + 1 + length], as: UTF8.self)
        }
        let length = u16(b, o + 1) - 4
        guard length > 0, o + 4 + length <= b.count else { return "" }
        let body = b[o + 4..<o + 4 + length]
        switch kind {
        case 0x40: return String(decoding: body, as: UTF8.self)
        case 0x90:
            let units = stride(from: body.startIndex, to: body.endIndex - 1, by: 2).map { UInt16(b[$0]) | UInt16(b[$0 + 1]) << 8 }
            return String(decoding: units, as: UTF16.self)
        default: return ""
        }
    }

    static func u16(_ b: [UInt8], _ o: Int) -> Int {
        o >= 0 && o + 2 <= b.count ? Int(b[o]) | Int(b[o + 1]) << 8 : 0
    }

    static func u32(_ b: [UInt8], _ o: Int) -> Int {
        o >= 0 && o + 4 <= b.count ? u16(b, o) | u16(b, o + 2) << 16 : 0
    }
}
