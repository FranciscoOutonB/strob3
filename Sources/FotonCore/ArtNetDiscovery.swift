import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// An Art-Net node that answered an ArtPoll.
public struct ArtNetNode: Hashable, Identifiable, Sendable {
    public var ip: String
    public var shortName: String
    public var longName: String
    /// Output port-addresses (15-bit Art-Net universes, 0-based).
    public var universes: [Int]
    public var id: String { ip }

    public init(ip: String, shortName: String, longName: String, universes: [Int]) {
        self.ip = ip
        self.shortName = shortName
        self.longName = longName
        self.universes = universes
    }
}

public enum ArtNetPoll {
    /// ArtPoll (OpCode 0x2000), asking nodes to reply.
    public static func packet() -> [UInt8] {
        Array("Art-Net".utf8) + [0, 0x00, 0x20, 0, 14, 0x02, 0x00]
    }

    /// Parses an ArtPollReply (OpCode 0x2100).
    public static func parseReply(_ b: [UInt8]) -> ArtNetNode? {
        guard b.count >= 207, Array(b[0..<8]) == Array("Art-Net".utf8) + [0], b[8] == 0x00, b[9] == 0x21 else { return nil }
        let ip = "\(b[10]).\(b[11]).\(b[12]).\(b[13])"
        func text(_ range: Range<Int>) -> String {
            let bytes = b[range].prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        let net = Int(b[18] & 0x7F), sub = Int(b[19] & 0x0F)
        let ports = min(Int(b[173]), 4)
        var universes: [Int] = []
        for i in 0..<ports {
            let isOutput = b[174 + i] & 0x80 != 0
            if isOutput || b[174 + i] == 0 { universes.append(net << 8 | sub << 4 | Int(b[190 + i] & 0x0F)) }
        }
        return ArtNetNode(ip: ip, shortName: text(26..<44), longName: text(44..<108), universes: universes)
    }

    /// Broadcasts an ArtPoll from `interface` and collects replies for `timeout` seconds. Blocking: call off the main thread.
    public static func discover(interface: String?, broadcast: String, timeout: Double = 2) -> [ArtNetNode] {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        if let interface {
            var index = if_nametoindex(interface)
            if index != 0 { setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size)) }
        }
        // Replies go to port 6454; listen there (shared with other Art-Net software thanks to SO_REUSEPORT).
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = UInt16(6454).bigEndian
        local.sin_addr = in_addr(s_addr: INADDR_ANY)
        _ = withUnsafePointer(to: &local) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        } }
        var tv = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = UInt16(6454).bigEndian
        guard inet_pton(AF_INET, broadcast, &dest.sin_addr) == 1 else { return [] }
        let poll = packet()
        _ = poll.withUnsafeBytes { buf in
            withUnsafePointer(to: &dest) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            } }
        }

        var nodes: [String: ArtNetNode] = [:]
        var buffer = [UInt8](repeating: 0, count: 1024)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let n = recv(fd, &buffer, buffer.count, 0)
            guard n > 0, let node = parseReply(Array(buffer[0..<n])) else { continue }
            if var existing = nodes[node.ip] {
                existing.universes = Array(Set(existing.universes + node.universes)).sorted()
                nodes[node.ip] = existing
            } else {
                nodes[node.ip] = node
            }
        }
        return nodes.values.sorted { $0.ip < $1.ip }
    }
}
