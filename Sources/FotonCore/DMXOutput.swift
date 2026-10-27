import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Network protocols for sending DMX over Ethernet.
public enum DMXProtocol: String, Codable, CaseIterable, Sendable {
    case artNet = "Art-Net"
    case sACN = "sACN (E1.31)"
}

public struct OutputSettings: Codable, Hashable, Sendable {
    public var enabled = false
    public var proto: DMXProtocol = .artNet
    /// Art-Net destination (broadcast or a node's IP). For sACN, empty means multicast.
    public var host = "255.255.255.255"
    /// Art-Net universes are 0-based on the wire; app universe 1 maps to Art-Net universe `1 + artNetOffset - 1`.
    public var artNetOffset = 0
    public var sacnPriority = 100

    public init() {}
}

public enum DMXPacket {
    /// ArtDmx (OpCode 0x5000). `universe` is the 15-bit Art-Net port-address.
    public static func artDmx(universe: Int, sequence: UInt8, data: [UInt8]) -> [UInt8] {
        var p: [UInt8] = Array("Art-Net".utf8) + [0]
        p += [0x00, 0x50]                      // OpCode, little endian
        p += [0x00, 14]                        // Protocol version 14
        p += [sequence, 0]                     // Sequence, physical port
        p += [UInt8(universe & 0xFF), UInt8((universe >> 8) & 0x7F)] // SubUni, Net
        let length = data.count + (data.count % 2) // must be even
        p += [UInt8(length >> 8), UInt8(length & 0xFF)]
        p += data
        if data.count % 2 == 1 { p.append(0) }
        return p
    }

    /// E1.31 data packet with 512 slots.
    public static func sacn(universe: Int, sequence: UInt8, priority: Int, cid: [UInt8], sourceName: String, data: [UInt8]) -> [UInt8] {
        let slots = Array(data.prefix(512)) + [UInt8](repeating: 0, count: max(0, 512 - data.count))
        let total = 126 + slots.count
        var p: [UInt8] = []
        func u16(_ v: Int) { p += [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        func u32(_ v: Int) { p += [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }

        // Root layer
        u16(0x0010); u16(0x0000)
        p += [0x41, 0x53, 0x43, 0x2D, 0x45, 0x31, 0x2E, 0x31, 0x37, 0x00, 0x00, 0x00]
        u16(0x7000 | (total - 16)); u32(0x0000_0004)
        p += cid.prefix(16) + [UInt8](repeating: 0, count: max(0, 16 - cid.count))
        // Framing layer
        u16(0x7000 | (total - 38)); u32(0x0000_0002)
        var name = Array(sourceName.utf8.prefix(63))
        name += [UInt8](repeating: 0, count: 64 - name.count)
        p += name
        p.append(UInt8(clamping: priority))
        u16(0)            // sync address
        p.append(sequence)
        p.append(0)       // options
        u16(universe)
        // DMP layer
        u16(0x7000 | (total - 115))
        p += [0x02, 0xA1]
        u16(0x0000); u16(0x0001); u16(slots.count + 1)
        p.append(0x00)    // start code
        p += slots
        return p
    }

    public static func sacnMulticastAddress(universe: Int) -> String {
        "239.255.\((universe >> 8) & 0xFF).\(universe & 0xFF)"
    }
}

/// Minimal UDP sender with broadcast enabled (Network.framework doesn't do broadcast well).
public final class UDPSender: @unchecked Sendable {
    private let fd: Int32

    public init?() {
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        var ttl: UInt8 = 8
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
    }

    deinit { close(fd) }

    @discardableResult
    public func send(_ bytes: [UInt8], host: String, port: UInt16) -> Bool {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return false }
        let sent = bytes.withUnsafeBytes { buf in
            withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sent == bytes.count
    }
}

/// Sends rendered frames using the configured protocol. Call `send` from a single serial queue.
public final class DMXOutput: @unchecked Sendable {
    private let udp = UDPSender()
    private var sequence: UInt8 = 0
    private let cid: [UInt8] = withUnsafeBytes(of: UUID().uuid) { Array($0) }
    public private(set) var lastError: String?

    public init() {}

    public func send(frames: [Int: [UInt8]], settings: OutputSettings) {
        guard settings.enabled, let udp else { return }
        sequence = sequence &+ 1
        if settings.proto == .sACN, sequence == 0 { sequence = 1 } // 0 is valid but some receivers dislike it
        var ok = true
        for (universe, data) in frames {
            switch settings.proto {
            case .artNet:
                let packet = DMXPacket.artDmx(universe: max(0, universe - 1 + settings.artNetOffset), sequence: sequence, data: data)
                ok = udp.send(packet, host: settings.host, port: 6454) && ok
            case .sACN:
                let packet = DMXPacket.sacn(universe: universe, sequence: sequence, priority: settings.sacnPriority,
                                            cid: cid, sourceName: "Foton", data: data)
                let host = settings.host.isEmpty || settings.host == "255.255.255.255"
                    ? DMXPacket.sacnMulticastAddress(universe: universe) : settings.host
                ok = udp.send(packet, host: host, port: 5568) && ok
            }
        }
        lastError = ok ? nil : String(cString: strerror(errno))
    }
}
