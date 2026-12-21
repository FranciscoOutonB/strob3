import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Serves track data like a player's dbserver: the port query on 12523 and the dbserver itself.
/// Answers the requests Foton and Beat Link-style clients make for metadata, beat grids, cues, waveforms
/// and analysis tags (PWV5, PSSI).
public final class DBServerHost: @unchecked Sendable {
    /// Tracks by rekordbox id.
    private var library: [Int: TrackMetadata] = [:]
    private let lock = NSLock()
    private var listeners: [Int32] = []
    private var running = true
    public private(set) var port: UInt16 = 0
    public private(set) var queryPort: UInt16 = 0
    /// Player number reported in the setup reply.
    public let device: UInt8

    /// - Parameters:
    ///   - queryPort: 12523 on a real network; 0 picks a free port (tests).
    ///   - port: dbserver port (real players use 1051); 0 picks a free one.
    public init(device: UInt8, queryPort: UInt16 = 12523, port: UInt16 = 1051) throws {
        self.device = device
        let db = try Self.listen(port: port)
        let query: (fd: Int32, port: UInt16)
        do { query = try Self.listen(port: queryPort) } catch {
            close(db.fd)
            throw error
        }
        listeners = [db.fd, query.fd]
        self.port = db.port
        self.queryPort = query.port
        accept(query.fd) { [weak self] fd in self?.answerPortQuery(fd) }
        accept(db.fd) { [weak self] fd in self?.serve(fd) }
    }

    deinit { stop() }

    public func stop() {
        lock.lock()
        running = false
        let fds = listeners
        listeners = []
        lock.unlock()
        for fd in fds {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
    }

    public func setTrack(_ track: TrackMetadata?, id: Int) {
        lock.lock()
        library[id] = track
        lock.unlock()
    }

    private func track(_ id: Int) -> TrackMetadata? {
        lock.lock()
        defer { lock.unlock() }
        return library[id]
    }

    // MARK: Sockets

    private static func listen(port: UInt16) throws -> (fd: Int32, port: UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { throw DBServerError.connection("socket") }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, Darwin.listen(fd, 8) == 0 else {
            close(fd)
            throw DBServerError.connection("El puerto TCP \(port) está ocupado")
        }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return (fd, UInt16(bigEndian: actual.sin_port))
    }

    private func accept(_ listener: Int32, _ handle: @escaping @Sendable (Int32) -> Void) {
        let t = Thread { [weak self] in
            while self?.isRunning == true {
                let fd = Darwin.accept(listener, nil, nil)
                guard fd >= 0 else { if self?.isRunning != true { return } else { continue } }
                var one: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                var tv = timeval(tv_sec: 30, tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                // One thread per connection, so cap them: a real booth has at most a handful of players.
                guard self?.claimConnection() == true else { close(fd); continue }
                Thread.detachNewThread {
                    handle(fd)
                    self?.releaseConnection()
                }
            }
        }
        t.name = "dbserver accept"
        t.start()
    }

    private var connections = 0
    static let maxConnections = 16

    private func claimConnection() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard connections < Self.maxConnections else { return false }
        connections += 1
        return true
    }

    private func releaseConnection() {
        lock.lock()
        connections -= 1
        lock.unlock()
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    /// "RemoteDBServer" → the dbserver port, two bytes.
    private func answerPortQuery(_ fd: Int32) {
        defer { close(fd) }
        guard let head = try? DBServerClient.receive(fd, 4) else { return }
        let length = Int(head[0]) << 24 | Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3])
        guard length > 0, length < 256, let name = try? DBServerClient.receive(fd, length),
              String(decoding: name.prefix { $0 != 0 }, as: UTF8.self) == "RemoteDBServer" else { return }
        try? DBServerClient.send(fd, [UInt8(port >> 8), UInt8(port & 0xFF)])
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        do {
            let hello = DBField.number4(1).encoded()
            guard try DBServerClient.receive(fd, hello.count) == hello else { return }
            try DBServerClient.send(fd, hello)
            var menuID = 0
            while isRunning {
                let request = try DBMessage.read { try DBServerClient.receive(fd, $0) }
                for reply in respond(to: request, menuID: &menuID) {
                    try DBServerClient.send(fd, reply.encoded())
                }
            }
        } catch {
            // Client closed or sent something we don't understand.
        }
    }

    // MARK: Requests

    /// - Parameter menuID: track of the last metadata request on this connection (the render request doesn't repeat it).
    func respond(to r: DBMessage, menuID: inout Int) -> [DBMessage] {
        let tx = r.transaction
        func id(_ i: Int) -> Int { r.arguments[safe: i]?.number ?? 0 }
        func blob(_ type: UInt16, _ bytes: [UInt8], extra: [DBField] = []) -> [DBMessage] {
            [DBMessage(transaction: tx, type: type, arguments: [.number4(UInt32(r.type)), .number4(0),
                                                                 .number4(UInt32(bytes.count)), .binary(bytes)] + extra)]
        }
        let missing = [DBMessage(transaction: tx, type: 0x4000, arguments: [.number4(UInt32(r.type)), .number4(0xFFFF_FFFF)])]
        switch r.type {
        case 0x0000: // setup
            return [DBMessage(transaction: tx, type: 0x4000, arguments: [.number4(0), .number4(UInt32(device))])]
        case 0x2002: // track metadata request: how many menu items there are
            guard let t = track(id(1)) else { return missing }
            menuID = id(1)
            let count = DBEncode.metadataItems(t, id: id(1), transaction: tx).count
            return [DBMessage(transaction: tx, type: 0x4000, arguments: [.number4(UInt32(r.type)), .number4(UInt32(count))])]
        case 0x3000: // render menu
            guard let t = track(menuID) else { return missing }
            return [DBMessage(transaction: tx, type: 0x4001, arguments: [.number4(0), .number4(0)])]
                + DBEncode.metadataItems(t, id: menuID, transaction: tx)
                + [DBMessage(transaction: tx, type: 0x4201, arguments: [])]
        case 0x2003: // artwork by id
            lock.lock()
            let art = library.values.first { ($0.artworkID ?? -1) == id(1) && $0.artwork != nil }?.artwork
            lock.unlock()
            guard let art else { return missing }
            return blob(0x4002, [UInt8](art))
        case 0x2204:
            guard let t = track(id(1)) else { return missing }
            return blob(0x4602, DBEncode.beatGrid(t.beatGrid), extra: [.number4(0)])
        case 0x2B04:
            guard let t = track(id(1)) else { return missing }
            return blob(0x4E02, DBEncode.extendedCues(t.cues), extra: [.number4(UInt32(t.cues.count)), .number4(0)])
        case 0x2104:
            guard let t = track(id(1)) else { return missing }
            return blob(0x4702, DBEncode.originalCues(t.cues), extra: [.number4(UInt32(t.cues.count))])
        case 0x2004:
            guard let t = track(id(2)) else { return missing }
            return blob(0x4402, DBEncode.waveformPreview(t.waveformPreview))
        case 0x2904:
            guard let t = track(id(1)) else { return missing }
            return blob(0x4A02, DBEncode.waveformDetail(t.waveformDetail))
        case 0x2C04:
            guard let t = track(id(1)) else { return missing }
            let tag = UInt32(id(2))
            var section: [UInt8]?
            if tag == DBParse.tagNumber("PWV5"), !t.colorWaveform.isEmpty {
                section = DBEncode.colorWaveformTag(t.colorWaveform)
            } else if tag == DBParse.tagNumber("PSSI"), let s = t.structure {
                section = DBEncode.structureTag(s)
            }
            guard let section else {
                return [DBMessage(transaction: tx, type: 0x4F02, arguments: [.number4(UInt32(r.type)), .number4(0),
                                                                             .number4(0), .binary([])])]
            }
            return blob(0x4F02, DBEncode.be(section.count, 4) + section)
        default:
            return missing
        }
    }
}
