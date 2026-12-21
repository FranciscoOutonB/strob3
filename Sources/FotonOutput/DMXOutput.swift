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
    /// BSD name of the network interface to send from (e.g. "en0"); nil lets the system route.
    public var interface: String?

    /// USB DMX interface (Enttec DMX USB Pro or compatible), one universe.
    public var usbEnabled = false
    /// Serial device path, e.g. /dev/cu.usbserial-EN123456.
    public var usbDevice: String?
    public var usbUniverse = 1
    /// Per-universe destinations (a node's IP); universes without a route use `host`.
    public var routes: [UniverseRoute] = []

    public init() {}

    /// Destination for a universe on the network.
    public func host(for universe: Int) -> String {
        routes.first { $0.universe == universe && !$0.host.isEmpty }?.host ?? host
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, proto, host, artNetOffset, sacnPriority, interface, usbEnabled, usbDevice, usbUniverse, routes
    }

    /// Fields added later are optional so older shows keep opening.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = OutputSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        proto = try c.decodeIfPresent(DMXProtocol.self, forKey: .proto) ?? d.proto
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? d.host
        artNetOffset = try c.decodeIfPresent(Int.self, forKey: .artNetOffset) ?? d.artNetOffset
        sacnPriority = try c.decodeIfPresent(Int.self, forKey: .sacnPriority) ?? d.sacnPriority
        interface = try c.decodeIfPresent(String.self, forKey: .interface)
        usbEnabled = try c.decodeIfPresent(Bool.self, forKey: .usbEnabled) ?? d.usbEnabled
        usbDevice = try c.decodeIfPresent(String.self, forKey: .usbDevice)
        usbUniverse = try c.decodeIfPresent(Int.self, forKey: .usbUniverse) ?? d.usbUniverse
        routes = try c.decodeIfPresent([UniverseRoute].self, forKey: .routes) ?? []
    }
}

/// Sends one universe to a specific IP (an Art-Net node or sACN receiver).
/// A named output setup to switch between rigs ("Nodo ArtNet-512", "Depence en este Mac"…).
public struct OutputPreset: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var settings: OutputSettings

    public init(name: String, settings: OutputSettings) {
        self.name = name
        self.settings = settings
    }
}

public struct UniverseRoute: Codable, Hashable, Identifiable, Sendable {
    public var universe: Int
    public var host: String
    public var id: Int { universe }

    public init(universe: Int, host: String) {
        self.universe = universe
        self.host = host
    }
}

/// An IPv4 network interface of this Mac.
public struct NetworkInterface: Hashable, Identifiable, Sendable {
    public var name: String
    public var address: String
    public var netmask: String
    public var broadcast: String?
    public var id: String { name }

    /// macOS gave it an automatic address (169.254.x.x) because nothing assigned one: devices with a fixed IP
    /// in another range (Art-Net nodes on 2.x or 10.x) can't be reached until it's configured by hand.
    public var isLinkLocal: Bool { address.hasPrefix("169.254.") }

    /// IPv4 interfaces that are up, loopback excluded.
    public static func list() -> [NetworkInterface] {
        var result: [NetworkInterface] = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            let flags = Int32(ifa.pointee.ifa_flags)
            guard let addr = ifa.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: ifa.pointee.ifa_name)
            let ip = string(addr)
            let mask = ifa.pointee.ifa_netmask.map(string) ?? ""
            let broadcast = flags & IFF_BROADCAST != 0 ? ifa.pointee.ifa_dstaddr.map(string) : nil
            result.append(NetworkInterface(name: name, address: ip, netmask: mask, broadcast: broadcast))
        }
        return result.sorted { $0.name < $1.name }
    }

    /// Hardware address of an interface (6 bytes), from its AF_LINK entry.
    public static func mac(of name: String) -> [UInt8]? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = cursor {
            defer { cursor = ifa.pointee.ifa_next }
            guard String(cString: ifa.pointee.ifa_name) == name, let addr = ifa.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_LINK) else { continue }
            return addr.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { dl -> [UInt8]? in
                let length = Int(dl.pointee.sdl_alen)
                guard length == 6 else { return nil }
                let offset = Int(dl.pointee.sdl_nlen)
                return withUnsafeBytes(of: dl.pointee.sdl_data) { raw in
                    // sdl_data is declared short; the address may run past it, so read from the struct base.
                    _ = raw
                    let base = UnsafeRawPointer(dl).advanced(by: MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)! + offset)
                    return (0..<6).map { base.load(fromByteOffset: $0, as: UInt8.self) }
                }
            }
        }
        return nil
    }

    private static func string(_ sa: UnsafeMutablePointer<sockaddr>) -> String {
        sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
            var addr = sin.pointee.sin_addr
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN))
            return String(cString: buffer)
        }
    }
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

protocol DatagramOutput: AnyObject {
    var lastErrno: Int32 { get }
    func bind(to name: String?) -> Bool
    func send(_ bytes: [UInt8], host: String, port: UInt16) -> Bool
}

/// Minimal UDP sender with broadcast enabled.
public final class UDPSender: DatagramOutput, @unchecked Sendable {
    private let fd: Int32
    private var bindingValid = true
    public private(set) var boundInterface: String?
    /// errno of the last failed send (EINVAL for an address that isn't an IPv4), 0 after a good one.
    public private(set) var lastErrno: Int32 = 0

    /// - Parameter sourcePort: local port to send from. Art-Net nodes expect 6454 (some drop anything else);
    ///   shared with other Art-Net software through SO_REUSEPORT. Falls back to any port if it can't be bound.
    public init?(sourcePort: UInt16? = nil) {
        fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        if let sourcePort {
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
            var local = sockaddr_in()
            local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            local.sin_family = sa_family_t(AF_INET)
            local.sin_port = sourcePort.bigEndian
            local.sin_addr = in_addr(s_addr: INADDR_ANY)
            _ = withUnsafePointer(to: &local) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            } }
        }
        var ttl: UInt8 = 8
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
        // Never block the output thread on a full buffer or a flaky interface: a frame that can't go now is
        // dropped (the next one carries the same state 25 ms later).
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }

    deinit { close(fd) }

    /// Forces packets (unicast, broadcast and multicast) out of `name`; nil restores system routing.
    @discardableResult
    public func bind(to name: String?) -> Bool {
        guard !bindingValid || name != boundInterface else { return true }
        var index: UInt32 = name.map { if_nametoindex($0) } ?? 0
        guard name == nil || index != 0 else { return false }
        bindingValid = false
        guard setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size)) == 0 else { return false }
        var mcast = in_addr(s_addr: INADDR_ANY)
        if let name, let iface = NetworkInterface.list().first(where: { $0.name == name }) {
            inet_pton(AF_INET, iface.address, &mcast)
        }
        guard setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &mcast, socklen_t(MemoryLayout<in_addr>.size)) == 0 else { return false }
        bindingValid = true
        boundInterface = name
        return true
    }

    @discardableResult
    public func send(_ bytes: [UInt8], host: String, port: UInt16) -> Bool {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            lastErrno = EINVAL
            return false
        }
        let sent = bytes.withUnsafeBytes { buf in
            withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        if sent == bytes.count {
            lastErrno = 0
            return true
        }
        let code = errno
        // A full buffer is momentary: the frame is dropped, it isn't an error to show.
        lastErrno = code
        if code == EAGAIN || code == ENOBUFS { return true }
        return false
    }
}

/// Enttec DMX USB Pro (and compatible "Pro" widgets) over its USB serial port.
public final class EnttecProOutput: @unchecked Sendable {
    public let path: String
    private var fd: Int32 = -1

    public init(path: String) {
        self.path = path
    }

    deinit { close() }

    /// Serial ports that look like USB DMX interfaces.
    public static func availableDevices() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        return names.filter { $0.hasPrefix("cu.usbserial") || $0.hasPrefix("cu.usbmodem") }
            .sorted().map { "/dev/" + $0 }
    }

    /// "Output Only Send DMX Packet" (label 6): 0x7E, label, length LSB/MSB, start code + 512 slots, 0xE7.
    public static func packet(_ data: [UInt8]) -> [UInt8] {
        let slots = Array(data.prefix(512)) + [UInt8](repeating: 0, count: max(0, 512 - data.count))
        let length = slots.count + 1
        return [0x7E, 6, UInt8(length & 0xFF), UInt8(length >> 8), 0x00] + slots + [0xE7]
    }

    private func open() -> Bool {
        if fd >= 0 { return true }
        fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return false }
        var t = termios()
        tcgetattr(fd, &t)
        cfmakeraw(&t)
        cfsetspeed(&t, speed_t(B57600)) // the widget ignores the rate; it only needs a raw port
        t.c_cflag |= tcflag_t(CLOCAL | CREAD)
        tcsetattr(fd, TCSANOW, &t)
        return true
    }

    public func close() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
    }

    @discardableResult
    public func send(_ data: [UInt8]) -> Bool {
        guard open() else { return false }
        let bytes = Self.packet(data)
        let written = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        if written != bytes.count {
            close() // unplugged or busy: reopen on the next frame
            return false
        }
        return true
    }
}

protocol FrameOutput: Sendable {
    var lastError: String? { get }
    func send(frames: [Int: [UInt8]], settings: OutputSettings) -> DMXOutput.Result
}

/// Sends rendered frames over the network and/or a USB interface. Call `send` from a single serial queue.
public final class DMXOutput: FrameOutput, @unchecked Sendable {
    /// Sends from an ephemeral port: binding 6454 here would swallow the nodes' unicast replies to ArtPoll.
    private var udp: (any DatagramOutput)?
    private let openSocket: () -> (any DatagramOutput)?
    private let uptime: () -> Double
    private var retry: (interface: String?, deadline: Double, message: String)?
    private var usb: EnttecProOutput?
    private var sequence: UInt8 = 0
    private let cid: [UInt8] = withUnsafeBytes(of: UUID().uuid) { Array($0) }
    public private(set) var lastError: String?

    public convenience init() {
        self.init(openSocket: { UDPSender() }, uptime: { ProcessInfo.processInfo.systemUptime })
    }

    init(openSocket: @escaping () -> (any DatagramOutput)?, uptime: @escaping () -> Double) {
        self.openSocket = openSocket
        self.uptime = uptime
    }

    public enum Result: Sendable { case idle, sent, dropped, failed }

    /// A frame succeeds only when all requested local writes succeed.
    @discardableResult
    public func send(frames: [Int: [UInt8]], settings: OutputSettings) -> Result {
        var errors: [String] = []
        let network = sendNetwork(frames, settings, &errors)
        sendUSB(frames, settings, &errors)
        lastError = errors.isEmpty ? nil : errors.joined(separator: " · ")
        if !errors.isEmpty { return .failed }
        if case .idle = network, settings.usbEnabled { return .sent }
        return network
    }

    private func sendNetwork(_ frames: [Int: [UInt8]], _ settings: OutputSettings, _ errors: inout [String]) -> Result {
        guard settings.enabled, !frames.isEmpty else { return .idle }
        if let retry, retry.interface == settings.interface, uptime() < retry.deadline {
            errors.append(retry.message)
            return .failed
        }
        retry = nil
        if udp == nil { udp = openSocket() }
        guard let udp, udp.bind(to: settings.interface) else {
            let message = udp == nil ? "No se pudo abrir la salida UDP"
                : "No se pudo usar la interfaz " + (settings.interface ?? "del sistema")
            self.udp = nil
            retry = (settings.interface, uptime() + 1, message)
            errors.append(message)
            return .failed
        }
        sequence = sequence &+ 1
        if settings.proto == .sACN, sequence == 0 { sequence = 1 } // 0 is valid but some receivers dislike it
        var dropped = false
        var ok = true
        var failure: Int32 = 0
        for (universe, data) in frames {
            switch settings.proto {
            case .artNet:
                let packet = DMXPacket.artDmx(universe: max(0, universe - 1 + settings.artNetOffset), sequence: sequence, data: data)
                if !udp.send(packet, host: settings.host(for: universe), port: 6454) { ok = false; failure = udp.lastErrno }
            case .sACN:
                let packet = DMXPacket.sacn(universe: universe, sequence: sequence, priority: settings.sacnPriority,
                                            cid: cid, sourceName: "STROB3", data: data)
                let routed = settings.host(for: universe)
                let host = routed.isEmpty || routed == "255.255.255.255"
                    ? DMXPacket.sacnMulticastAddress(universe: universe) : routed
                if !udp.send(packet, host: host, port: 5568) { ok = false; failure = udp.lastErrno }
            }
            switch udp.lastErrno {
            case EAGAIN, ENOBUFS: dropped = true
            case ENETDOWN, EADDRNOTAVAIL, ENXIO, EBADF, ENOTSOCK:
                // Finish the other routes with the local reference, then rebind next frame.
                self.udp = nil
            default: break
            }
        }
        if !ok {
            errors.append(Self.describe(networkError: failure))
            return .failed
        }
        return dropped ? .dropped : .sent
    }

    /// Marks errors the operator fixes in macOS's Local Network privacy setting.
    public static let localNetworkHint = "Red local"

    /// What a failed send means, in words an operator can act on.
    public static func describe(networkError code: Int32) -> String {
        switch code {
        case EHOSTUNREACH, EPERM, EACCES:
            "macOS no deja salir a la red. Permite STROB3 en Ajustes del Sistema › Privacidad y seguridad › \(localNetworkHint)."
        case ENETUNREACH, ENETDOWN:
            "No hay red: conecta el cable o el Wi‑Fi de la red de luces, o elige otra interfaz."
        case EADDRNOTAVAIL:
            "La interfaz elegida no tiene dirección IP. Revisa el cable o elige otra interfaz."
        case EINVAL:
            "La dirección de destino no es una IP válida. Revisa la configuración de salida."
        case 0:
            "No se pudo enviar por la red."
        default:
            "Red: \(String(cString: strerror(code)))"
        }
    }

    private func sendUSB(_ frames: [Int: [UInt8]], _ settings: OutputSettings, _ errors: inout [String]) {
        guard settings.usbEnabled, let path = settings.usbDevice else {
            usb?.close()
            usb = nil
            if settings.usbEnabled { errors.append("USB: selecciona un dispositivo") }
            return
        }
        if usb?.path != path {
            usb?.close()
            usb = EnttecProOutput(path: path)
        }
        let data = frames[settings.usbUniverse] ?? [UInt8](repeating: 0, count: 512)
        if usb?.send(data) != true { errors.append("USB: no se pudo abrir \((path as NSString).lastPathComponent)") }
    }
}
