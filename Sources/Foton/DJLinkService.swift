import Foundation
import FotonCore
import Observation
#if canImport(Darwin)
import Darwin
#endif

/// Pro DJ Link ingest: announces a virtual CDJ, listens to players (status, beats, precise position),
/// fetches metadata from their dbserver, or runs simulated decks.
@MainActor @Observable
final class DJLinkService {
    var enabled = UserDefaults.standard.bool(forKey: "djlinkEnabled") {
        didSet { UserDefaults.standard.set(enabled, forKey: "djlinkEnabled"); restart() }
    }
    var simulate = UserDefaults.standard.bool(forKey: "djlinkSimulate") {
        didSet { UserDefaults.standard.set(simulate, forKey: "djlinkSimulate"); restart() }
    }
    /// Interface the CDJs are on (nil = first with a broadcast address).
    var interface: String? = UserDefaults.standard.string(forKey: "djlinkInterface") {
        didSet { UserDefaults.standard.set(interface, forKey: "djlinkInterface"); restart() }
    }
    /// Our device number on the network (7 stays clear of players 1–6).
    var virtualDevice = 7

    private(set) var message: String?
    /// Bumped at UI rate so views refresh without following every packet.
    private(set) var revision = 0

    @ObservationIgnored private(set) var state = DJLinkState()
    @ObservationIgnored private var simulator: DJLinkSimulator?
    @ObservationIgnored private var sockets: [UDPEndpoint] = []
    @ObservationIgnored private var keepAliveTimer: Timer?
    @ObservationIgnored private var metadataCache: [TrackKey: TrackMetadata] = [:]
    @ObservationIgnored private var fetching = Set<TrackKey>()
    /// When a fetch last failed, so retries wait a while.
    @ObservationIgnored private var failedAt: [TrackKey: Double] = [:]
    @ObservationIgnored private var ticks = 0

    /// Called on every beat of the tempo master: (effective BPM, beat within bar).
    @ObservationIgnored var onMasterBeat: ((Double, Int) -> Void)?

    var now: Double { ProcessInfo.processInfo.systemUptime }
    var isActive: Bool { enabled }

    var players: [DJPlayer] {
        _ = revision
        return state.players.values.sorted { $0.number < $1.number }
    }

    // MARK: Lifecycle

    func start() { restart() }

    private func restart() {
        sockets = []
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
        state.reset()
        simulator = nil
        message = nil
        guard enabled else { revision &+= 1; return }
        if simulate {
            simulator = DJLinkSimulator(time: now)
            message = "Simulador: 2 decks virtuales"
            revision &+= 1
            return
        }
        guard let iface = chosenInterface() else {
            message = "No hay una interfaz de red con broadcast"
            return
        }
        do {
            for port in [DJLink.announcePort, DJLink.beatPort, DJLink.statusPort] {
                sockets.append(try UDPEndpoint(port: port, interface: iface.name) { [weak self] bytes in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(bytes) } }
                })
            }
        } catch {
            message = "No se pudieron abrir los puertos 50000–50002: \(error.localizedDescription)"
            sockets = []
            return
        }
        let mac = NetworkInterface.mac(of: iface.name) ?? [0, 0, 0, 0, 0, 0]
        let ip = iface.address.split(separator: ".").compactMap { UInt8($0) }
        let packet = DJLink.keepAlive(name: "Foton", device: virtualDevice, mac: mac, ip: ip)
        let broadcast = iface.broadcast ?? "255.255.255.255"
        let sender = sockets.first
        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
            sender?.send(packet, to: broadcast, port: DJLink.announcePort)
        }
        sender?.send(packet, to: broadcast, port: DJLink.announcePort)
        message = "Escuchando en \(iface.name) (\(iface.address)) como dispositivo \(virtualDevice)"
        revision &+= 1
    }

    private func chosenInterface() -> NetworkInterface? {
        let all = NetworkInterface.list()
        if let interface, let match = all.first(where: { $0.name == interface }) { return match }
        return all.first { $0.broadcast != nil }
    }

    // MARK: Packets

    private func received(_ bytes: [UInt8]) {
        guard let packet = DJLink.parse(bytes) else { return }
        handle(packet)
    }

    private func handle(_ packet: DJLink.Packet) {
        let changed = state.apply(packet, at: now)
        if case .beat(let beat) = packet, state.players[beat.device]?.isMaster == true {
            onMasterBeat?(beat.effectiveBPM, beat.beatInBar)
        }
        for number in changed { loadMetadata(for: number) }
    }

    /// Runs every engine frame: feeds the simulator, forgets silent players, refreshes the UI at ~10 Hz.
    func tick() {
        guard enabled else { return }
        if var sim = simulator {
            for packet in sim.packets(at: now) { handle(packet) }
            simulator = sim
        }
        ticks &+= 1
        if ticks % 20 == 0 { state.expire(at: now) }
        // Players whose track has no metadata yet (status came before their IP, or a fetch failed): try again.
        if ticks % 40 == 0 {
            for (number, player) in state.players where player.trackKey != nil && player.metadata == nil {
                loadMetadata(for: number)
            }
        }
        if ticks % 4 == 0 { revision &+= 1 }
    }

    // MARK: Metadata

    private func loadMetadata(for number: Int) {
        guard let key = state.players[number]?.trackKey else { return }
        if let cached = metadataCache[key] {
            state.setMetadata(cached, for: key)
            return
        }
        if let sim = simulator, let metadata = sim.metadata(for: key) {
            metadataCache[key] = metadata
            state.setMetadata(metadata, for: key)
            return
        }
        guard key.trackType == 1, !fetching.contains(key), let ip = state.players[key.player]?.ip, !ip.isEmpty,
              now - (failedAt[key] ?? -.infinity) > 10 else { return }
        // Queries must come from a player number nobody is using.
        let used = Set(state.players.keys)
        guard let device = [4, 3, 2, 1, 5, 6].first(where: { !used.contains($0) }) else {
            message = "Sin número de player libre para pedir metadata (hay 6 players)"
            return
        }
        fetching.insert(key)
        Task.detached {
            let result = Result { try DBServerClient.fetch(ip: ip, key: key, device: UInt8(device)) }
            await MainActor.run {
                self.fetching.remove(key)
                switch result {
                case .success(let metadata):
                    self.metadataCache[key] = metadata
                    self.state.setMetadata(metadata, for: key)
                    self.revision &+= 1
                case .failure(let error):
                    self.failedAt[key] = self.now
                    self.message = "Metadata de \(ip): \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: Simulator controls

    var simulatorDecks: [DJLinkSimulator.Deck] {
        _ = revision
        return simulator?.decks ?? []
    }

    func simulatorPlay(_ number: Int, _ playing: Bool) {
        simulator?.setPlaying(number, playing, at: now)
        revision &+= 1
    }

    func simulatorSeek(_ number: Int, toMs ms: Int) {
        simulator?.seek(number, toMs: ms, at: now)
        revision &+= 1
    }

    func simulatorMaster(_ number: Int) {
        simulator?.masterDeck = number
        revision &+= 1
    }
}

/// UDP socket on a shared port (other DJ software may be listening too), bound to an interface.
final class UDPEndpoint: @unchecked Sendable {
    private let fd: Int32
    private let source: DispatchSourceRead

    init(port: UInt16, interface: String?, onReceive: @escaping @Sendable ([UInt8]) -> Void) throws {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        if let interface {
            var index = if_nametoindex(interface)
            if index != 0 { setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size)) }
        }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EADDRINUSE
            close(fd)
            throw POSIXError(code)
        }
        self.fd = fd
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "foton.djlink.\(port)"))
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 2048)
            let n = recv(fd, &buffer, buffer.count, 0)
            if n > 0 { onReceive(Array(buffer[0..<n])) }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    deinit { source.cancel() }

    func send(_ bytes: [UInt8], to host: String, port: UInt16) {
        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &dest.sin_addr) == 1 else { return }
        _ = bytes.withUnsafeBytes { buf in
            withUnsafePointer(to: &dest) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
}
