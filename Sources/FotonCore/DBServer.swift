import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Client for the players' "dbserver" (TCP), which serves track metadata, beat grids, cues and waveforms.
/// Message format from the dysentery documentation / Beat Link.
public enum DBField: Equatable, Sendable {
    case number1(UInt8)
    case number2(UInt16)
    case number4(UInt32)
    case binary([UInt8])
    case string(String)

    public var number: Int? {
        switch self {
        case .number1(let v): Int(v)
        case .number2(let v): Int(v)
        case .number4(let v): Int(v)
        default: nil
        }
    }

    public var text: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var bytes: [UInt8]? {
        if case .binary(let b) = self { return b }
        return nil
    }

    /// Tag used in a message's argument type list.
    var argumentTag: UInt8 {
        switch self {
        case .string: 0x02
        case .binary: 0x03
        default: 0x06
        }
    }

    public func encoded() -> [UInt8] {
        switch self {
        case .number1(let v): return [0x0F, v]
        case .number2(let v): return [0x10] + be(UInt32(v), 2)
        case .number4(let v): return [0x11] + be(v, 4)
        case .binary(let b): return [0x14] + be(UInt32(b.count), 4) + b
        case .string(let s):
            let units = Array(s.utf16) + [0]
            return [0x26] + be(UInt32(units.count), 4) + units.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
        }
    }
}

private func be(_ v: UInt32, _ size: Int) -> [UInt8] {
    (0..<size).reversed().map { UInt8((v >> (8 * UInt32($0))) & 0xFF) }
}

public struct DBMessage: Equatable, Sendable {
    public static let magic: UInt32 = 0x8723_49AE
    public var transaction: UInt32
    public var type: UInt16
    public var arguments: [DBField]

    public init(transaction: UInt32, type: UInt16, arguments: [DBField]) {
        self.transaction = transaction
        self.type = type
        self.arguments = arguments
    }

    public func encoded() -> [UInt8] {
        var tags = arguments.prefix(12).map(\.argumentTag)
        tags += [UInt8](repeating: 0, count: 12 - tags.count)
        var out = DBField.number4(Self.magic).encoded() + DBField.number4(transaction).encoded()
            + DBField.number2(type).encoded() + DBField.number1(UInt8(arguments.count)).encoded()
            + DBField.binary(tags).encoded()
        for (i, arg) in arguments.enumerated() {
            // A zero-length blob is left out entirely after its length field.
            if case .binary(let b) = arg, b.isEmpty, i > 0 { continue }
            out += arg.encoded()
        }
        return out
    }

    /// Largest blob or string a peer may announce. Lengths come off the network, and without a cap one packet
    /// could make us allocate gigabytes. Artwork and waveforms stay well under 16 MB.
    static let maxBlob = 16 << 20
    static let maxString = 1 << 16

    /// Reads one message using `read(n)`, which must return exactly n bytes (or throw).
    public static func read(_ read: (Int) throws -> [UInt8]) throws -> DBMessage {
        func field() throws -> DBField {
            let tag = try read(1)[0]
            func number(_ n: Int) throws -> UInt32 { try read(n).reduce(0) { $0 << 8 | UInt32($1) } }
            switch tag {
            case 0x0F: return .number1(UInt8(try number(1)))
            case 0x10: return .number2(UInt16(try number(2)))
            case 0x11: return .number4(try number(4))
            case 0x14:
                let length = Int(try number(4))
                guard length <= maxBlob else { throw DBServerError.protocolError("Bloque de \(length) bytes") }
                return .binary(try read(length))
            case 0x26:
                let count = Int(try number(4))
                guard count <= maxString else { throw DBServerError.protocolError("Texto de \(count) caracteres") }
                let bytes = try read(count * 2)
                var units = stride(from: 0, to: bytes.count, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
                if units.last == 0 { units.removeLast() }
                return .string(String(decoding: units, as: UTF16.self))
            default:
                throw DBServerError.protocolError("Campo desconocido 0x\(String(tag, radix: 16))")
            }
        }
        guard case .number4(let m) = try field(), m == magic else { throw DBServerError.protocolError("Sin número mágico") }
        guard case .number4(let tx) = try field(), case .number2(let type) = try field(),
              case .number1(let count) = try field(), case .binary(let tags) = try field() else {
            throw DBServerError.protocolError("Cabecera inválida")
        }
        var args: [DBField] = []
        for i in 0..<Int(count) {
            let tag = i < tags.count ? tags[i] : 0x06
            // Zero-length blobs are not sent; the previous argument holds the length.
            if tag == 0x03, let last = args.last?.number, last == 0 {
                args.append(.binary([]))
                continue
            }
            args.append(try field())
        }
        return DBMessage(transaction: tx, type: type, arguments: args)
    }
}

public enum DBServerError: Error, LocalizedError, Equatable {
    case connection(String)
    case protocolError(String)
    case notFound

    public var errorDescription: String? {
        switch self {
        case .connection(let s): "Conexión: \(s)"
        case .protocolError(let s): "Protocolo: \(s)"
        case .notFound: "Track no encontrado"
        }
    }
}

// MARK: - Response parsing (pure, testable)

public enum DBParse {
    /// Menu items (type 0x4101) of a metadata response, into a track.
    public static func metadata(from items: [DBMessage], into t: inout TrackMetadata) {
        for item in items where item.type == 0x4101 && item.arguments.count >= 7 {
            let value = item.arguments[1].number ?? 0
            let label = item.arguments[3].text ?? ""
            switch (item.arguments[6].number ?? 0) & 0xFFFF {
            case 0x0004:
                t.title = label
                if let art = item.arguments[safe: 8]?.number, art > 0 { t.artworkID = art }
            case 0x0007: t.artist = label
            case 0x0002: t.album = label
            case 0x000B: t.durationSeconds = value
            case 0x000D: t.bpm = Double(value) / 100
            case 0x000F: t.key = label
            default: break
            }
        }
    }

    static func le(_ b: [UInt8], _ offset: Int, _ size: Int) -> Int {
        guard offset >= 0, offset + size <= b.count else { return 0 }
        return (0..<size).reduce(0) { $0 | Int(b[offset + $1]) << (8 * $1) }
    }

    /// Beat grid blob: 20-byte header, then 16-byte little-endian entries.
    public static func beatGrid(_ blob: [UInt8]) -> [BeatGridEntry] {
        stride(from: 20, to: blob.count - 15, by: 16).map {
            BeatGridEntry(beatInBar: le(blob, $0, 2), bpm: Double(le(blob, $0 + 2, 2)) / 100, timeMs: le(blob, $0 + 4, 4))
        }
    }

    /// Original cue list (0x4702): 36-byte entries, positions in half-frames (1/150 s).
    public static func cues(original blob: [UInt8]) -> [DJCue] {
        stride(from: 0, to: blob.count - 35, by: 36).compactMap { o in
            let isLoop = blob[o] != 0, isCue = blob[o + 1] != 0, hot = Int(blob[o + 2])
            guard isCue || hot != 0 else { return nil }
            let start = le(blob, o + 12, 4) * 1000 / 150
            let end = le(blob, o + 16, 4) * 1000 / 150
            return DJCue(hotCue: hot, isLoop: isLoop, positionMs: start, loopEndMs: isLoop ? end : nil)
        }
    }

    /// Extended (nxs2) cue list (0x4E02): variable entries with name and color, positions in ms.
    public static func cues(extended blob: [UInt8], count: Int) -> [DJCue] {
        var out: [DJCue] = []
        var o = 0
        for _ in 0..<max(count, 0) {
            let size = le(blob, o, 4)
            guard size > 0, o + min(size, 0x14) <= blob.count else { break }
            let hot = Int(blob[safe: o + 4] ?? 0), flag = Int(blob[safe: o + 6] ?? 0)
            if hot != 0 || flag != 0 {
                var name = ""
                var commentBytes = 0
                if size > 0x49 {
                    commentBytes = le(blob, o + 0x48, 2)
                    let start = o + 0x4A, end = min(start + max(commentBytes - 2, 0), blob.count)
                    if start < end {
                        let units = stride(from: start, to: end - 1, by: 2).map { UInt16(blob[$0]) | UInt16(blob[$0 + 1]) << 8 }
                        name = String(decoding: units, as: UTF16.self)
                    }
                }
                let c = o + commentBytes + 0x4E
                let rgb = [blob[safe: c + 1] ?? 0, blob[safe: c + 2] ?? 0, blob[safe: c + 3] ?? 0]
                out.append(DJCue(hotCue: hot, isLoop: flag == 2, positionMs: le(blob, o + 12, 4),
                                 loopEndMs: flag == 2 ? le(blob, o + 16, 4) : nil, name: name,
                                 color: rgb == [0, 0, 0] ? nil : rgb))
            }
            o += size
        }
        return out
    }

    /// Preview: 400 two-byte columns (height, whiteness); keeps the heights.
    public static func waveformPreview(_ blob: [UInt8]) -> [UInt8] {
        guard blob.count >= 800 else { return blob.map { $0 & 0x1F } }
        return (0..<400).map { blob[$0 * 2] & 0x1F }
    }

    /// PWV5 color detail tagged section: header length at 4, count at 0x10, 2-byte entries.
    public static func colorWaveform(_ tag: [UInt8]) -> [UInt16] {
        guard tag.count >= 0x18, Array(tag[0..<4]) == Array("PWV5".utf8) else { return [] }
        let header = be(tag, 4, 4)
        // Never trust the count: it can't be more than the bytes that follow the header.
        let count = min(be(tag, 0x10, 4), max(tag.count - header, 0) / 2)
        return (0..<count).compactMap { i in
            let o = header + i * 2
            return o + 1 < tag.count ? UInt16(tag[o]) << 8 | UInt16(tag[o + 1]) : nil
        }
    }

    static func be(_ b: [UInt8], _ offset: Int, _ size: Int) -> Int {
        guard offset >= 0, offset + size <= b.count else { return 0 }
        return b[offset..<offset + size].reduce(0) { $0 << 8 | Int($1) }
    }

    /// Analysis tag names and file extensions are sent as byte-reversed numbers ("PWV4" → 0x34565750).
    public static func tagNumber(_ text: String) -> UInt32 {
        let bytes = Array(text.utf8.prefix(4)) + [UInt8](repeating: 0, count: max(0, 4 - text.utf8.count))
        return bytes.reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// Detail: 19 leading bytes, then one byte per half-frame.
    public static func waveformDetail(_ blob: [UInt8]) -> [UInt8] {
        blob.count > 19 ? Array(blob[19...]) : []
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

// MARK: - Network client

public final class DBServerClient {
    private let fd: Int32
    private var transaction: UInt32 = 1
    /// Device number we pose as in requests (must be a player number, 1–4 or 1–6).
    public let device: UInt8

    static let menuMain: UInt8 = 0x01
    static let menuData: UInt8 = 0x08

    /// Asks the player which TCP port its dbserver listens on.
    public static func port(ip: String, queryPort: UInt16 = 12523, timeout: Double = 2) throws -> UInt16 {
        let fd = try connect(ip: ip, port: queryPort, timeout: timeout)
        defer { close(fd) }
        try send(fd, [0x00, 0x00, 0x00, 0x0F] + Array("RemoteDBServer".utf8) + [0])
        let reply = try receive(fd, 2)
        return UInt16(reply[0]) << 8 | UInt16(reply[1])
    }

    public init(ip: String, port: UInt16, device: UInt8, timeout: Double = 3) throws {
        self.device = device
        fd = try Self.connect(ip: ip, port: port, timeout: timeout)
        do {
            let hello = DBField.number4(1).encoded()
            try Self.send(fd, hello)
            guard try Self.receive(fd, hello.count) == hello else { throw DBServerError.protocolError("Saludo inválido") }
            try Self.send(fd, DBMessage(transaction: 0xFFFF_FFFE, type: 0x0000, arguments: [.number4(UInt32(device))]).encoded())
            let reply = try read()
            guard reply.type == 0x4000 else { throw DBServerError.protocolError("Setup rechazado") }
        } catch {
            close(fd)
            throw error
        }
    }

    deinit { close(fd) }

    private func read() throws -> DBMessage {
        try DBMessage.read { try Self.receive(fd, $0) }
    }

    private func dmst(_ menu: UInt8, slot: Int, trackType: Int) -> DBField {
        .number4(UInt32(device) << 24 | UInt32(menu) << 16 | UInt32(slot & 0xFF) << 8 | UInt32(trackType & 0xFF))
    }

    private func request(_ type: UInt16, _ args: [DBField]) throws -> DBMessage {
        let message = DBMessage(transaction: transaction, type: type, arguments: args)
        transaction &+= 1
        try Self.send(fd, message.encoded())
        return try read()
    }

    public func metadata(slot: Int, trackType: Int, id: Int, into t: inout TrackMetadata) throws {
        let available = try request(0x2002, [dmst(Self.menuMain, slot: slot, trackType: trackType), .number4(UInt32(id))])
        guard available.type == 0x4000, let count = available.arguments[safe: 1]?.number, count != 0xFFFF_FFFF, count > 0 else {
            throw DBServerError.notFound
        }
        let n = UInt32(min(count, 64))
        _ = try request(0x3000, [dmst(Self.menuMain, slot: slot, trackType: trackType), .number4(0), .number4(n),
                                 .number4(0), .number4(n), .number4(0)])
        var items: [DBMessage] = []
        while true {
            let m = try read()
            if m.type == 0x4201 { break }
            items.append(m)
        }
        DBParse.metadata(from: items, into: &t)
    }

    public func beatGrid(slot: Int, trackType: Int, id: Int) throws -> [BeatGridEntry] {
        let r = try request(0x2204, [dmst(Self.menuData, slot: slot, trackType: trackType), .number4(UInt32(id))])
        return r.type == 0x4602 ? DBParse.beatGrid(r.arguments[safe: 3]?.bytes ?? []) : []
    }

    public func cues(slot: Int, trackType: Int, id: Int) throws -> [DJCue] {
        let ext = try request(0x2B04, [dmst(Self.menuData, slot: slot, trackType: trackType), .number4(UInt32(id)), .number4(0)])
        if ext.type == 0x4E02, let blob = ext.arguments[safe: 3]?.bytes, !blob.isEmpty {
            return DBParse.cues(extended: blob, count: ext.arguments[safe: 4]?.number ?? 0)
        }
        let r = try request(0x2104, [dmst(Self.menuData, slot: slot, trackType: trackType), .number4(UInt32(id))])
        return r.type == 0x4702 ? DBParse.cues(original: r.arguments[safe: 3]?.bytes ?? []) : []
    }

    public func artwork(slot: Int, trackType: Int, artworkID: Int) throws -> Data? {
        let r = try request(0x2003, [dmst(Self.menuData, slot: slot, trackType: trackType), .number4(UInt32(artworkID))])
        guard r.type == 0x4002, let blob = r.arguments[safe: 3]?.bytes, !blob.isEmpty else { return nil }
        return Data(blob)
    }

    public func waveformPreview(slot: Int, trackType: Int, id: Int) throws -> [UInt8] {
        let r = try request(0x2004, [dmst(Self.menuData, slot: slot, trackType: trackType), .number4(1),
                                     .number4(UInt32(id)), .number4(0)])
        return r.type == 0x4402 ? DBParse.waveformPreview(r.arguments[safe: 3]?.bytes ?? []) : []
    }

    public func waveformDetail(slot: Int, trackType: Int, id: Int) throws -> [UInt8] {
        let r = try request(0x2904, [dmst(Self.menuMain, slot: slot, trackType: trackType), .number4(UInt32(id)), .number4(0)])
        return r.type == 0x4A02 ? DBParse.waveformDetail(r.arguments[safe: 3]?.bytes ?? []) : []
    }

    /// A section of the track's rekordbox analysis files ("PSSI" in "EXT", "PWV5" in "EXT"…), as a tagged
    /// section starting at its fourcc.
    public func analysisTag(_ tag: String, file: String, slot: Int, trackType: Int, id: Int) throws -> [UInt8]? {
        let r = try request(0x2C04, [dmst(Self.menuMain, slot: slot, trackType: trackType), .number4(UInt32(id)),
                                     .number4(DBParse.tagNumber(tag)), .number4(DBParse.tagNumber(file))])
        guard r.type == 0x4F02, let blob = r.arguments[safe: 3]?.bytes, blob.count > 4 else { return nil }
        return Array(blob[4...]) // the first 4 bytes are a length
    }

    /// Everything about a track, best effort: each part that fails is left empty.
    public static func fetch(ip: String, key: TrackKey, device: UInt8, queryPort: UInt16 = 12523) throws -> TrackMetadata {
        let port = try port(ip: ip, queryPort: queryPort)
        let client = try DBServerClient(ip: ip, port: port, device: device)
        var t = TrackMetadata()
        try client.metadata(slot: key.slot, trackType: key.trackType, id: key.rekordboxID, into: &t)
        t.beatGrid = (try? client.beatGrid(slot: key.slot, trackType: key.trackType, id: key.rekordboxID)) ?? []
        t.cues = (try? client.cues(slot: key.slot, trackType: key.trackType, id: key.rekordboxID)) ?? []
        if let art = t.artworkID {
            t.artwork = try? client.artwork(slot: key.slot, trackType: key.trackType, artworkID: art)
        }
        t.waveformPreview = (try? client.waveformPreview(slot: key.slot, trackType: key.trackType, id: key.rekordboxID)) ?? []
        t.waveformDetail = (try? client.waveformDetail(slot: key.slot, trackType: key.trackType, id: key.rekordboxID)) ?? []
        if let tag = try? client.analysisTag("PWV5", file: "EXT", slot: key.slot, trackType: key.trackType, id: key.rekordboxID) {
            t.colorWaveform = DBParse.colorWaveform(tag)
        }
        if let tag = try? client.analysisTag("PSSI", file: "EXT", slot: key.slot, trackType: key.trackType, id: key.rekordboxID) {
            t.structure = SongStructure.parse(tag, beatGrid: t.beatGrid, bpm: t.bpm)
        }
        return t
    }

    // MARK: Sockets

    static func connect(ip: String, port: UInt16, timeout: Double) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { throw DBServerError.connection("socket") }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { close(fd); throw DBServerError.connection("IP inválida") }
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if r != 0 && errno == EINPROGRESS {
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard poll(&pfd, 1, Int32(timeout * 1000)) == 1,
                  getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0, err == 0 else {
                close(fd)
                throw DBServerError.connection("No responde \(ip):\(port)")
            }
        } else if r != 0 {
            close(fd)
            throw DBServerError.connection("No se pudo conectar a \(ip):\(port)")
        }
        _ = fcntl(fd, F_SETFL, flags)
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    static func send(_ fd: Int32, _ bytes: [UInt8]) throws {
        var sent = 0
        while sent < bytes.count {
            let n = bytes[sent...].withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            guard n > 0 else { throw DBServerError.connection("Envío interrumpido") }
            sent += n
        }
    }

    static func receive(_ fd: Int32, _ count: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = out[got...].withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            guard n > 0 else { throw DBServerError.connection("Conexión cerrada o sin respuesta") }
            got += n
        }
        return out
    }
}
