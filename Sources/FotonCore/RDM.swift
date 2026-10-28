import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// RDM unique id: manufacturer + device.
public struct RDMUID: Hashable, Comparable, Sendable, CustomStringConvertible {
    public var manufacturer: UInt16
    public var device: UInt32

    public init(manufacturer: UInt16, device: UInt32) {
        self.manufacturer = manufacturer
        self.device = device
    }

    public init?(_ b: ArraySlice<UInt8>) {
        guard b.count >= 6 else { return nil }
        let a = Array(b.prefix(6))
        manufacturer = UInt16(a[0]) << 8 | UInt16(a[1])
        device = a[2...5].reduce(0) { $0 << 8 | UInt32($1) }
    }

    public var bytes: [UInt8] {
        [UInt8(manufacturer >> 8), UInt8(manufacturer & 0xFF),
         UInt8(device >> 24), UInt8(device >> 16 & 0xFF), UInt8(device >> 8 & 0xFF), UInt8(device & 0xFF)]
    }

    public var description: String { String(format: "%04X:%08X", manufacturer, device) }

    /// Foton's own controller id, in the prototyping manufacturer range.
    public static let controller = RDMUID(manufacturer: 0x7FF0, device: 0x464F_544E)

    public static func < (a: RDMUID, b: RDMUID) -> Bool {
        (a.manufacturer, a.device) < (b.manufacturer, b.device)
    }
}

public enum RDMParameter: UInt16, Sendable {
    case deviceInfo = 0x0060
    case deviceModelDescription = 0x0080
    case manufacturerLabel = 0x0081
    case deviceLabel = 0x0082
    case dmxStartAddress = 0x00F0
    case identifyDevice = 0x1000
}

public enum RDMCommandClass: UInt8, Sendable {
    case get = 0x20, getResponse = 0x21, set = 0x30, setResponse = 0x31
}

public struct RDMMessage: Equatable, Sendable {
    public var destination: RDMUID
    public var source: RDMUID
    public var transaction: UInt8
    /// Port id in requests; response type in replies (0 = ACK).
    public var portOrResponse: UInt8
    public var commandClass: UInt8
    public var parameter: UInt16
    public var data: [UInt8]

    public init(destination: RDMUID, source: RDMUID = .controller, transaction: UInt8, portOrResponse: UInt8 = 1,
                commandClass: RDMCommandClass, parameter: RDMParameter, data: [UInt8] = []) {
        self.destination = destination
        self.source = source
        self.transaction = transaction
        self.portOrResponse = portOrResponse
        self.commandClass = commandClass.rawValue
        self.parameter = parameter.rawValue
        self.data = data
    }

    public var isAck: Bool { portOrResponse == 0 }

    /// Full RDM packet with start code 0xCC and checksum.
    public var bytes: [UInt8] {
        var b: [UInt8] = [0xCC, 0x01, UInt8(24 + data.count)]
        b += destination.bytes + source.bytes
        b += [transaction, portOrResponse, 0, 0, 0, commandClass, UInt8(parameter >> 8), UInt8(parameter & 0xFF), UInt8(data.count)]
        b += data
        let sum = b.reduce(0) { $0 &+ UInt16($1) }
        return b + [UInt8(sum >> 8), UInt8(sum & 0xFF)]
    }

    /// Parses a packet with or without the 0xCC start code; checks length and checksum.
    public static func parse(_ raw: [UInt8]) -> RDMMessage? {
        let b = raw.first == 0xCC ? raw : [0xCC] + raw
        guard b.count >= 26, b[1] == 0x01 else { return nil }
        let length = Int(b[2])
        guard length >= 24, b.count >= length + 2 else { return nil }
        let sum = b[0..<length].reduce(0) { $0 &+ UInt16($1) }
        guard UInt16(b[length]) << 8 | UInt16(b[length + 1]) == sum,
              let dest = RDMUID(b[3..<9]), let src = RDMUID(b[9..<15]) else { return nil }
        let pdl = Int(b[23])
        guard 24 + pdl <= length else { return nil }
        var m = RDMMessage(destination: dest, source: src, transaction: b[15], portOrResponse: b[16],
                           commandClass: .get, parameter: .deviceInfo, data: Array(b[24..<24 + pdl]))
        m.commandClass = b[20]
        m.parameter = UInt16(b[21]) << 8 | UInt16(b[22])
        return m
    }
}

/// What DEVICE_INFO tells about a fixture.
public struct RDMDeviceInfo: Equatable, Sendable {
    public var model: UInt16
    public var footprint: Int
    public var personality: Int
    public var personalityCount: Int
    public var startAddress: Int

    public init?(_ d: [UInt8]) {
        guard d.count >= 19 else { return nil }
        model = UInt16(d[2]) << 8 | UInt16(d[3])
        footprint = Int(d[10]) << 8 | Int(d[11])
        personality = Int(d[12])
        personalityCount = Int(d[13])
        startAddress = Int(d[14]) << 8 | Int(d[15])
    }
}

/// A device found by RDM discovery.
public struct RDMDevice: Identifiable, Equatable, Sendable {
    public var uid: RDMUID
    public var nodeIP: String
    /// Art-Net port-address the device hangs from.
    public var portAddress: Int
    public var info: RDMDeviceInfo?
    public var manufacturer = ""
    public var model = ""
    public var label = ""
    public var id: RDMUID { uid }

    public init(uid: RDMUID, nodeIP: String, portAddress: Int) {
        self.uid = uid
        self.nodeIP = nodeIP
        self.portAddress = portAddress
    }
}

/// RDM over Art-Net: ArtTodRequest / ArtTodData for discovery, ArtRdm for get/set.
public enum ArtRDM {
    static func header(_ op: UInt16) -> [UInt8] {
        Array("Art-Net".utf8) + [0, UInt8(op & 0xFF), UInt8(op >> 8), 0, 14]
    }

    /// Asks every node for its table of devices on the given port-addresses.
    public static func todRequest(portAddresses: [Int]) -> [UInt8] {
        let net = UInt8((portAddresses.first ?? 0) >> 8 & 0x7F)
        let addresses = portAddresses.prefix(32).map { UInt8($0 & 0xFF) }
        return header(0x8000) + [0, 0] + [UInt8](repeating: 0, count: 7) + [net, 0, UInt8(addresses.count)]
            + addresses + [UInt8](repeating: 0, count: 32 - addresses.count)
    }

    /// Port-address and UIDs listed in an ArtTodData packet.
    public static func parseTodData(_ b: [UInt8]) -> (portAddress: Int, uids: [RDMUID])? {
        guard b.count >= 28, Array(b[0..<8]) == Array("Art-Net".utf8) + [0], b[8] == 0x00, b[9] == 0x81 else { return nil }
        let portAddress = Int(b[21] & 0x7F) << 8 | Int(b[23])
        let count = Int(b[27])
        var uids: [RDMUID] = []
        for i in 0..<count {
            let o = 28 + i * 6
            guard o + 6 <= b.count, let uid = RDMUID(b[o..<o + 6]) else { break }
            uids.append(uid)
        }
        return (portAddress, uids)
    }

    public static func rdmPacket(_ m: RDMMessage, portAddress: Int) -> [UInt8] {
        header(0x8300) + [1, 0] + [UInt8](repeating: 0, count: 7)
            + [UInt8(portAddress >> 8 & 0x7F), 0, UInt8(portAddress & 0xFF)] + Array(m.bytes.dropFirst())
    }

    public static func parseRdmPacket(_ b: [UInt8]) -> RDMMessage? {
        guard b.count > 24, Array(b[0..<8]) == Array("Art-Net".utf8) + [0], b[8] == 0x00, b[9] == 0x83 else { return nil }
        return RDMMessage.parse(Array(b[24...]))
    }
}

/// Blocking RDM session over one UDP socket on port 6454. Use off the main thread.
public final class ArtRDMClient: @unchecked Sendable {
    private let fd: Int32
    private var transaction: UInt8 = 0

    public init?(interface: String?) {
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        if let interface {
            var index = if_nametoindex(interface)
            if index != 0 { setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size)) }
        }
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = UInt16(6454).bigEndian
        local.sin_addr = in_addr(s_addr: INADDR_ANY)
        _ = withUnsafePointer(to: &local) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        } }
        var tv = timeval(tv_sec: 0, tv_usec: 100_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit { close(fd) }

    private func send(_ bytes: [UInt8], to host: String) {
        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = UInt16(6454).bigEndian
        guard inet_pton(AF_INET, host, &dest.sin_addr) == 1 else { return }
        _ = bytes.withUnsafeBytes { buf in
            withUnsafePointer(to: &dest) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            } }
        }
    }

    /// Receives packets until `handle` returns true or the time runs out.
    private func receive(for timeout: Double, _ handle: ([UInt8], String) -> Bool) {
        var buffer = [UInt8](repeating: 0, count: 1500)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            var from = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                recvfrom(fd, &buffer, buffer.count, 0, $0, &length)
            } }
            guard n > 0 else { continue }
            var ip = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &from.sin_addr, &ip, socklen_t(INET_ADDRSTRLEN))
            if handle(Array(buffer[0..<n]), String(cString: ip)) { return }
        }
    }

    /// Lists the devices nodes report on `portAddresses`.
    public func discover(broadcast: String, portAddresses: [Int], timeout: Double = 3) -> [RDMDevice] {
        send(ArtRDM.todRequest(portAddresses: portAddresses), to: broadcast)
        var devices: [RDMUID: RDMDevice] = [:]
        receive(for: timeout) { packet, ip in
            if let tod = ArtRDM.parseTodData(packet) {
                for uid in tod.uids where devices[uid] == nil {
                    devices[uid] = RDMDevice(uid: uid, nodeIP: ip, portAddress: tod.portAddress)
                }
            }
            return false
        }
        return devices.values.sorted { $0.uid < $1.uid }
    }

    /// Sends one request and waits for the matching reply.
    public func request(_ device: RDMDevice, _ cc: RDMCommandClass, _ pid: RDMParameter, data: [UInt8] = [],
                        timeout: Double = 1) -> RDMMessage? {
        transaction &+= 1
        let message = RDMMessage(destination: device.uid, transaction: transaction, commandClass: cc, parameter: pid, data: data)
        send(ArtRDM.rdmPacket(message, portAddress: device.portAddress), to: device.nodeIP)
        var reply: RDMMessage?
        let tn = transaction
        receive(for: timeout) { packet, _ in
            guard let m = ArtRDM.parseRdmPacket(packet), m.source == device.uid, m.transaction == tn,
                  m.parameter == pid.rawValue, m.commandClass == cc.rawValue + 1 else { return false }
            reply = m
            return true
        }
        return reply
    }

    /// Reads info, labels and address.
    public func describe(_ device: RDMDevice) -> RDMDevice {
        var d = device
        func text(_ pid: RDMParameter) -> String {
            guard let r = request(device, .get, pid), r.isAck else { return "" }
            return String(decoding: r.data.prefix { $0 != 0 }, as: UTF8.self)
        }
        if let r = request(device, .get, .deviceInfo), r.isAck { d.info = RDMDeviceInfo(r.data) }
        d.manufacturer = text(.manufacturerLabel)
        d.model = text(.deviceModelDescription)
        d.label = text(.deviceLabel)
        return d
    }

    public func setStartAddress(_ device: RDMDevice, _ address: Int) -> Bool {
        let a = UInt16(clamping: address)
        return request(device, .set, .dmxStartAddress, data: [UInt8(a >> 8), UInt8(a & 0xFF)])?.isAck == true
    }

    public func identify(_ device: RDMDevice, _ on: Bool) -> Bool {
        request(device, .set, .identifyDevice, data: [on ? 1 : 0])?.isAck == true
    }
}
