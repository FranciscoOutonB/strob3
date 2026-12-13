import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Reads files straight from a player's USB or SD over NFS v2 (the players export their media that way).
/// Used when the player's dbserver won't answer us, e.g. with four real CDJs taking players 1–4 (the
/// approach of beat-link's Crate Digger).
public final class PlayerNFS {
    public enum Failure: LocalizedError {
        case noSuchSlot, timeout, rpc(String), nfs(String, UInt32), tooLarge(Int)
        public var errorDescription: String? {
            switch self {
            case .noSuchSlot: "Ese slot no se puede leer por red"
            case .timeout: "El player no respondió (NFS)"
            case .rpc(let m): "NFS: \(m)"
            case .nfs(let what, let status): "NFS \(what): error \(status)"
            case .tooLarge(let size): "El archivo del player es demasiado grande (\(size / 1_048_576) MB)"
            }
        }
    }

    /// Export path of a slot: SD is "/B/", USB is "/C/".
    public static func exportPath(slot: Int) -> String? {
        switch slot {
        case 2: "/B/"
        case 3: "/C/"
        default: nil
        }
    }

    /// Size and modification time of a file: enough to tell one export from another.
    public struct FileInfo: Hashable, Sendable {
        public let size: Int
        public let modified: UInt32
    }

    private let rpc: RPCSocket
    private let export: String
    private let mountPort: UInt16
    private let nfsPort: UInt16
    private var root: [UInt8] = []

    public init(ip: String, slot: Int) throws {
        guard let export = Self.exportPath(slot: slot) else { throw Failure.noSuchSlot }
        self.export = export
        rpc = try RPCSocket(ip: ip)
        // Portmapper: where mount (100005 v1) and NFS (100003 v2) listen.
        mountPort = try Self.portmap(rpc, program: 100_005, version: 1)
        nfsPort = (try? Self.portmap(rpc, program: 100_003, version: 2)) ?? 2049
        try mount()
    }

    private func mount() throws {
        let reply = try rpc.call(port: mountPort, program: 100_005, version: 1, procedure: 1,
                                 args: XDR.string(Self.utf16(export)))
        let status = XDR.u32(reply, 0)
        guard status == 0, reply.count >= 36 else { throw Failure.nfs("montar \(export)", status) }
        root = Array(reply[4..<36])
    }

    /// Handle and attributes of the file at `path`.
    private func resolve(_ path: String) throws -> (handle: [UInt8], info: FileInfo) {
        var handle = root
        var info = FileInfo(size: 0, modified: 0)
        for name in path.split(separator: "/") where !name.isEmpty {
            let reply = try nfs(4, handle + XDR.string(Self.utf16(String(name))))
            let status = XDR.u32(reply, 0)
            guard status == 0, reply.count >= 36 + 68 else { throw Failure.nfs("abrir \(name)", status) }
            handle = Array(reply[4..<36])
            // fattr: size is word 5, mtime seconds word 13.
            info = FileInfo(size: Int(XDR.u32(reply, 36 + 20)), modified: XDR.u32(reply, 36 + 52))
        }
        return (handle, info)
    }

    /// Size and date of a file, to know whether a cached copy is still good.
    public func info(_ path: String) throws -> FileInfo {
        try withReopen { try resolve(path).info }
    }

    /// Largest file we'll read off a player.
    static let maxFileSize = 512 << 20

    /// NFS "stale file handle": the players drop handles now and then, even mid-file.
    static let stale: UInt32 = 70
    /// NFS I/O error: a busy player sometimes answers this; asking again works.
    static let ioError: UInt32 = 5

    /// The whole file at `path` ("/PIONEER/rekordbox/export.pdb").
    public func read(_ path: String) throws -> Data {
        var (handle, info) = try withReopen { try resolve(path) }
        // The size comes from the player; a real export.pdb or ANLZ file is a few MB at most.
        guard info.size <= Self.maxFileSize else { throw Failure.tooLarge(info.size) }
        var data = Data(capacity: info.size)
        var trouble = 0
        // Never hang on a player that keeps refusing: give up and let the caller try later.
        let deadline = Date().addingTimeInterval(20)
        while data.count < info.size {
            guard Date() < deadline else { throw Failure.timeout }
            let want = min(8192, info.size - data.count)
            let reply = try nfs(6, handle + XDR.u32(UInt32(data.count)) + XDR.u32(UInt32(want)) + XDR.u32(0))
            let status = XDR.u32(reply, 0)
            if status == Self.stale || status == Self.ioError, trouble < 20 {
                // Find the file again (mounting again if needed) and go on from where we were.
                trouble += 1
                if status == Self.stale {
                    handle = try withReopen { try resolve(path).handle }
                } else {
                    usleep(50_000)
                }
                continue
            }
            guard status == 0, reply.count >= 4 + 68 + 4 else { throw Failure.nfs("leer \(path)", status) }
            let length = Int(XDR.u32(reply, 72))
            guard length > 0, reply.count >= 76 + length else { break }
            data.append(contentsOf: reply[76..<76 + length])
        }
        return data
    }

    /// Runs `work`; when the player calls the handles stale, mounts again (waiting a little if it's still busy).
    private func withReopen<T>(_ work: () throws -> T) throws -> T {
        var attempt = 0
        while true {
            do {
                return try work()
            } catch Failure.nfs(_, Self.stale) where attempt < 8 {
                attempt += 1
                if attempt > 1 { usleep(200_000) }
                try mount()
            }
        }
    }

    private func nfs(_ procedure: UInt32, _ args: [UInt8]) throws -> [UInt8] {
        try rpc.call(port: nfsPort, program: 100_003, version: 2, procedure: procedure, args: args)
    }

    /// Path elements go to the players in UTF-16LE.
    static func utf16(_ s: String) -> [UInt8] {
        s.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    }

    static func portmap(_ rpc: RPCSocket, program: UInt32, version: UInt32) throws -> UInt16 {
        let reply = try rpc.call(port: 111, program: 100_000, version: 2, procedure: 3,
                                 args: XDR.u32(program) + XDR.u32(version) + XDR.u32(17) + XDR.u32(0))
        let port = XDR.u32(reply, 0)
        guard port > 0, port < 65_536 else { throw Failure.rpc("el player no ofrece el programa \(program)") }
        return UInt16(port)
    }
}

/// ONC RPC over one UDP socket with AUTH_UNIX (uid 0). Short timeouts and many tries: on a 100 Mbit
/// adapter a reply split in IP fragments gets lost now and then, and waiting long for it is what's slow.
final class RPCSocket {
    private let fd: Int32
    private let ip: String
    private var xid = UInt32.random(in: 1...0x7FFF_FFFF)
    private var buffer = [UInt8](repeating: 0, count: 65_536)

    init(ip: String) throws {
        self.ip = ip
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw PlayerNFS.Failure.rpc("socket") }
        var tv = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var size: Int32 = 1 << 20
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit { close(fd) }

    func call(port: UInt16, program: UInt32, version: UInt32, procedure: UInt32, args: [UInt8]) throws -> [UInt8] {
        xid &+= 1
        let machine = XDR.string(Array("foton".utf8))
        let credentials = XDR.u32(0) + machine + XDR.u32(0) + XDR.u32(0) + XDR.u32(0)
        let message = XDR.u32(xid) + XDR.u32(0) + XDR.u32(2) + XDR.u32(program) + XDR.u32(version) + XDR.u32(procedure)
            + XDR.u32(1) + XDR.u32(UInt32(credentials.count)) + credentials + XDR.u32(0) + XDR.u32(0) + args
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { throw PlayerNFS.Failure.rpc("IP inválida") }
        for _ in 0..<12 {
            let sent = message.withUnsafeBytes { bytes in
                withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            guard sent == message.count else { continue }
            while true {
                let n = recv(fd, &buffer, buffer.count, 0)
                guard n > 0 else { break } // timeout: send again
                let r = Array(buffer[0..<n])
                guard r.count >= 24, XDR.u32(r, 0) == xid else { continue } // a late reply to an earlier try
                guard XDR.u32(r, 4) == 1, XDR.u32(r, 8) == 0 else { throw PlayerNFS.Failure.rpc("llamada rechazada") }
                let verifier = Int(XDR.u32(r, 16))
                let at = 20 + (verifier + 3) / 4 * 4
                guard r.count >= at + 4 else { throw PlayerNFS.Failure.rpc("respuesta corta") }
                let accept = XDR.u32(r, at)
                guard accept == 0 else { throw PlayerNFS.Failure.rpc("no aceptada (\(accept))") }
                return Array(r[(at + 4)...])
            }
        }
        throw PlayerNFS.Failure.timeout
    }
}

/// XDR encoding helpers (big-endian words, padded opaque data).
enum XDR {
    static func u32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    static func u32(_ b: [UInt8], _ at: Int) -> UInt32 {
        guard at + 4 <= b.count else { return 0 }
        return UInt32(b[at]) << 24 | UInt32(b[at + 1]) << 16 | UInt32(b[at + 2]) << 8 | UInt32(b[at + 3])
    }

    static func string(_ bytes: [UInt8]) -> [UInt8] {
        u32(UInt32(bytes.count)) + bytes + [UInt8](repeating: 0, count: (4 - bytes.count % 4) % 4)
    }
}

/// Track metadata read from a player's media over NFS. One session per medium, used by one request at a
/// time (a new mount makes the player drop the handles of the previous one). Each export.pdb is kept in
/// memory and on disk; the players add play history to it during the night, but the tracks in an older
/// copy stay right, so it's only read again for a track it doesn't have.
public final class PlayerMediaLibrary: @unchecked Sendable {
    private let lock = NSLock()
    private var databases: [PlayerNFS.FileInfo: RekordboxPDB] = [:]
    /// Latest database seen on each medium ("ip/slot").
    private var latest: [String: RekordboxPDB] = [:]
    private var sessions: [String: PlayerNFS] = [:]
    private var mediumLocks: [String: NSLock] = [:]
    private let cacheFolder: URL?

    static let databasePath = "/PIONEER/rekordbox/export.pdb"

    /// - Parameter cacheFolder: where export.pdb copies are kept between launches (nil = memory only).
    public init(cacheFolder: URL? = nil) {
        self.cacheFolder = cacheFolder
        if let cacheFolder { try? FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true) }
    }

    /// The current database of the medium in `slot` of the player at `ip`.
    public func database(ip: String, slot: Int) throws -> RekordboxPDB {
        try withSession(ip: ip, slot: slot) { medium, client in try download(medium, client) }
    }

    /// Everything Foton uses about a track: tags from export.pdb, beat grid, cues, waveforms and phrases from
    /// its ANLZ files, and the artwork.
    public func metadata(ip: String, slot: Int, rekordboxID: Int) throws -> TrackMetadata {
        try withSession(ip: ip, slot: slot) { medium, client in
            var pdb = value { latest[medium] }
            if pdb?.tracks[rekordboxID] == nil { pdb = try download(medium, client) }
            guard let track = pdb?.tracks[rekordboxID] else { throw DBServerError.notFound }
            var t = TrackMetadata()
            t.title = track.title
            t.artist = track.artist
            t.album = track.album
            t.key = track.key
            t.durationSeconds = track.durationSeconds
            if track.bpm > 0 { t.bpm = track.bpm }
            if !track.analyzePath.isEmpty {
                let dat = try client.read(track.analyzePath)
                let ext = try? client.read(String(track.analyzePath.dropLast(3)) + "EXT")
                ANLZ.load(dat: [UInt8](dat), ext: ext.map { [UInt8]($0) }, into: &t)
            }
            if !track.artworkPath.isEmpty, let art = try? client.read(track.artworkPath) {
                t.artwork = art
                t.artworkID = rekordboxID
            }
            return t
        }
    }

    /// Runs `work` alone on the medium's session (opened if needed, dropped if something fails).
    private func withSession<T>(ip: String, slot: Int, _ work: (String, PlayerNFS) throws -> T) throws -> T {
        let medium = "\(ip)/\(slot)"
        let mediumLock = value { () -> NSLock in
            if let l = mediumLocks[medium] { return l }
            let l = NSLock()
            mediumLocks[medium] = l
            return l
        }
        mediumLock.lock()
        defer { mediumLock.unlock() }
        let client = try value { sessions[medium] } ?? PlayerNFS(ip: ip, slot: slot)
        value { sessions[medium] = client }
        do {
            return try work(medium, client)
        } catch {
            value { sessions[medium] = nil }
            throw error
        }
    }

    /// Reads the medium's export.pdb unless an identical copy is cached.
    private func download(_ medium: String, _ client: PlayerNFS) throws -> RekordboxPDB {
        let info = try client.info(Self.databasePath)
        if let pdb = value({ databases[info] }) {
            value { latest[medium] = pdb }
            return pdb
        }
        let file = cacheFolder?.appendingPathComponent("export-\(info.size)-\(info.modified).pdb")
        let pdb: RekordboxPDB
        if let file, let data = try? Data(contentsOf: file), data.count == info.size, let cached = try? RekordboxPDB(data: data) {
            pdb = cached
        } else {
            let data = try client.read(Self.databasePath)
            pdb = try RekordboxPDB(data: data)
            if let file { try? data.write(to: file, options: .atomic) }
        }
        value {
            databases[info] = pdb
            latest[medium] = pdb
        }
        return pdb
    }

    private func value<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
