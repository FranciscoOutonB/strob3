import AVFoundation
import Foundation
import FotonCore
import Observation
import SwiftUI
#if canImport(Darwin)
import Darwin
#endif

/// A track the virtual players can load.
struct LibraryTrack: Identifiable, Hashable {
    var id: Int
    var title: String
    var artist: String
    var bpm: Double
    var seconds: Int

    func metadata() -> TrackMetadata {
        DJLinkSimulator.makeTrack(title, artist, bpm: bpm, seconds: seconds)
    }
}

/// Waveform overview of a loaded track: one column per pixel bucket, with height and color.
struct Overview {
    var heights: [Double] = []
    var colors: [Color] = []

    init() {}

    init(_ t: TrackMetadata, columns: Int = 400) {
        let wave = t.colorWaveform
        guard !wave.isEmpty else { return }
        for c in 0..<columns {
            let start = c * wave.count / columns, end = max(start + 1, (c + 1) * wave.count / columns)
            let slice = wave[start..<min(end, wave.count)]
            let peak = slice.max { ($0 >> 2) & 0x1F < ($1 >> 2) & 0x1F } ?? 0
            heights.append(Double((peak >> 2) & 0x1F) / 31)
            colors.append(Self.color(peak))
        }
    }

    static func color(_ entry: UInt16) -> Color {
        Color(red: Double(entry >> 13 & 7) / 7, green: Double(entry >> 10 & 7) / 7, blue: Double(entry >> 7 & 7) / 7)
    }
}

/// Up to four virtual CDJ-3000s on the network: keep-alives, status, beats, precise position and a dbserver.
@MainActor @Observable
final class CDJRig {
    static let library: [LibraryTrack] = [
        LibraryTrack(id: 1001, title: "Acid Rain", artist: "Virtual CDJ", bpm: 128, seconds: 360),
        LibraryTrack(id: 1002, title: "Warehouse Tool", artist: "Virtual CDJ", bpm: 124, seconds: 420),
        LibraryTrack(id: 1003, title: "Peak Time Driver", artist: "Virtual CDJ", bpm: 132, seconds: 300),
        LibraryTrack(id: 1004, title: "Breaks Roller", artist: "Virtual CDJ", bpm: 136, seconds: 330),
        LibraryTrack(id: 1005, title: "Deep Hour", artist: "Virtual CDJ", bpm: 118, seconds: 480),
        LibraryTrack(id: 1006, title: "Trance Lift", artist: "Virtual CDJ", bpm: 138, seconds: 390),
        LibraryTrack(id: 1007, title: "Hard Groove", artist: "Virtual CDJ", bpm: 145, seconds: 280),
        LibraryTrack(id: 1008, title: "Minimal Loop", artist: "Virtual CDJ", bpm: 126, seconds: 540),
    ]

    var interfaceName = UserDefaults.standard.string(forKey: "interface") {
        didSet { UserDefaults.standard.set(interfaceName, forKey: "interface"); restartNetwork() }
    }
    var deckCount = UserDefaults.standard.object(forKey: "deckCount") as? Int ?? 2 {
        didSet { UserDefaults.standard.set(deckCount, forKey: "deckCount"); rebuildDecks() }
    }
    var sending = true {
        didSet { restartNetwork() }
    }
    /// Pitch fader range in percent (CDJ-3000: 6, 10, 16, wide = 100).
    var pitchRange = 16.0

    private(set) var error: String?
    /// Other Pro DJ Link devices heard on the network (number → name · ip).
    private(set) var peers: [Int: String] = [:]
    /// Bumped at UI rate so views redraw positions.
    private(set) var frame = 0
    private(set) var syncing: Set<Int> = []
    private(set) var overviews: [Int: Overview] = [:]

    /// Analysed tracks found in the chosen rekordbox folder or USB.
    private(set) var library: [AnalyzedTrack] = []
    private(set) var scanning = false
    private(set) var libraryMessage: String?
    var libraryFolder = UserDefaults.standard.string(forKey: "libraryFolder") {
        didSet { UserDefaults.standard.set(libraryFolder, forKey: "libraryFolder") }
    }
    /// Real tracks loaded per deck (demo tracks have none).
    private(set) var sources: [Int: AnalyzedTrack] = [:]
    private(set) var loading: Set<Int> = []
    /// Decks with Master Tempo on (pitch changes speed but not key).
    private(set) var masterTempo: Set<Int> = []
    /// Channel fader per deck; the deck is "on air" while it's up.
    private(set) var volumes: [Int: Double] = [:]

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var audio: [Int: DeckAudio] = [:]
    @ObservationIgnored private(set) var sim: DJLinkSimulator
    @ObservationIgnored private var sender = UDPSender()
    @ObservationIgnored private var dbserver: DBServerHost?
    @ObservationIgnored private var listener: Int32 = -1
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var peerSeen: [Int: Double] = [:]

    var now: Double { ProcessInfo.processInfo.systemUptime }

    init() {
        sim = DJLinkSimulator(decks: [], master: 1)
        sim.playerName = "CDJ-3000"
        rebuildDecks()
        restartNetwork()
        if let folder = libraryFolder { scanLibrary(URL(fileURLWithPath: folder)) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    // MARK: Decks

    var decks: [DJLinkSimulator.Deck] {
        _ = frame
        return sim.decks
    }

    private func rebuildDecks() {
        let old = sim.decks
        let count = min(max(deckCount, 1), 4)
        let decks = (1...count).map { n -> DJLinkSimulator.Deck in
            if let existing = old.first(where: { $0.number == n }) { return existing }
            let entry = Self.library[(n - 1) % Self.library.count]
            return .init(number: n, rekordboxID: entry.id, track: entry.metadata(), since: now, onAir: n == 1)
        }
        sim = DJLinkSimulator(decks: decks, master: decks.contains { $0.number == sim.masterDeck } ? sim.masterDeck : 1)
        sim.playerName = "CDJ-3000"
        for d in decks where overviews[d.number] == nil { overviews[d.number] = Overview(d.track) }
        for d in decks where audio[d.number] == nil {
            let deckAudio = DeckAudio(engine: engine)
            deckAudio.volume = Float(volumes[d.number] ?? (d.onAir ? 1 : 0))
            audio[d.number] = deckAudio
            if volumes[d.number] == nil { volumes[d.number] = d.onAir ? 1 : 0 }
        }
        for (n, deckAudio) in audio where !decks.contains(where: { $0.number == n }) {
            deckAudio.detach()
            audio[n] = nil
            sources[n] = nil
        }
        overviews = overviews.filter { n, _ in decks.contains { $0.number == n } }
        syncing = syncing.filter { n in decks.contains { $0.number == n } }
        publishTracks()
    }

    private func publishTracks() {
        for d in sim.decks { dbserver?.setTrack(d.track, id: d.rekordboxID) }
        frame &+= 1
    }

    func deck(_ n: Int) -> DJLinkSimulator.Deck? { decks.first { $0.number == n } }

    func position(_ n: Int) -> Double {
        _ = frame
        return sim.positionMs(of: n, at: now) ?? 0
    }

    func togglePlay(_ n: Int) {
        guard let d = deck(n) else { return }
        sim.setPlaying(n, !d.playing, at: now)
        syncAudio(n)
        frame &+= 1
    }

    /// CUE: back to the memory cue before the playhead (or the start) and pause.
    func cue(_ n: Int) {
        guard let d = deck(n) else { return }
        let ms = position(n)
        let target = d.track.cues.filter { $0.hotCue == 0 && Double($0.positionMs) < ms - 50 }.map(\.positionMs).max() ?? 0
        sim.setPlaying(n, false, at: now)
        sim.seek(n, toMs: target, at: now)
        syncAudio(n)
        frame &+= 1
    }

    func hotCue(_ n: Int, _ cue: DJCue) {
        sim.seek(n, toMs: cue.positionMs, at: now)
        syncAudio(n)
        frame &+= 1
    }

    func seek(_ n: Int, fraction: Double) {
        guard let d = deck(n) else { return }
        let ms = Int(Double(d.track.durationSeconds * 1000) * min(max(fraction, 0), 1))
        sim.seek(n, toMs: snapToBeat(d, ms), at: now)
        syncAudio(n)
        frame &+= 1
    }

    /// Beat jump by `beats` (negative goes back), keeping the beat phase.
    func jump(_ n: Int, beats: Int) {
        guard let d = deck(n), let bpm = d.track.bpm, bpm > 0 else { return }
        let ms = position(n) + Double(beats) * 60_000 / bpm
        let length = Double(d.track.durationSeconds * 1000)
        sim.seek(n, toMs: Int(min(max(ms, 0), length)), at: now)
        syncAudio(n)
        frame &+= 1
    }

    private func snapToBeat(_ d: DJLinkSimulator.Deck, _ ms: Int) -> Int {
        d.track.beatGrid.min { abs($0.timeMs - ms) < abs($1.timeMs - ms) }?.timeMs ?? ms
    }

    func setPitch(_ n: Int, _ pitch: Double) {
        syncing.remove(n)
        sim.setPitch(n, min(max(pitch, -pitchRange), pitchRange), at: now)
        updateRate(n)
        frame &+= 1
    }

    func setMaster(_ n: Int) {
        sim.masterDeck = n
        syncing.remove(n)
        frame &+= 1
    }

    func toggleSync(_ n: Int) {
        if syncing.contains(n) { syncing.remove(n) } else if n != sim.masterDeck { syncing.insert(n) }
    }

    func setOnAir(_ n: Int, _ on: Bool) {
        setVolume(n, on ? max(volumes[n] ?? 1, 0.8) : 0)
    }

    func load(_ n: Int, _ entry: LibraryTrack) {
        let track = entry.metadata()
        sources[n] = nil
        try? audio[n]?.load(nil)
        sim.load(n, track: track, rekordboxID: entry.id, at: now)
        overviews[n] = Overview(track)
        publishTracks()
    }

    // MARK: Real tracks

    /// Loads a rekordbox-analysed track: analysis for the network, audio to listen to.
    func load(_ n: Int, _ track: AnalyzedTrack) {
        guard !loading.contains(n) else { return }
        loading.insert(n)
        Task {
            defer { loading.remove(n) }
            var metadata = await Task.detached { track.metadata() }.value
            await Self.readTags(track.audio, into: &metadata)
            do {
                try audio[n]?.load(track.audio)
            } catch {
                libraryMessage = "No se pudo abrir el audio de «\(metadata.title)»: \(error.localizedDescription)"
                return
            }
            if let ms = audio[n]?.lengthMs { metadata.durationSeconds = ms / 1000 }
            sources[n] = track
            sim.load(n, track: metadata, rekordboxID: track.rekordboxID, at: now)
            overviews[n] = Overview(metadata)
            publishTracks()
        }
    }

    /// Title, artist, album and key from the file's tags (the analysis files don't carry them).
    static func readTags(_ url: URL, into t: inout TrackMetadata) async {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return }
        for item in items {
            guard let value = try? await item.load(.stringValue), !value.isEmpty else { continue }
            switch item.commonKey {
            case .commonKeyTitle?: t.title = value
            case .commonKeyArtist?: t.artist = value
            case .commonKeyAlbumName?: t.album = value
            default:
                if item.identifier == .id3MetadataInitialKey {
                    t.key = value
                }
            }
        }
    }

    func scanLibrary(_ folder: URL) {
        scanning = true
        libraryMessage = nil
        libraryFolder = folder.path
        Task {
            let found = await Task.detached { RekordboxLibrary.scan(folder) }.value
            library = found
            scanning = false
            libraryMessage = found.isEmpty ? "No se encontraron canciones analizadas en \(folder.path)" : nil
        }
    }

    func setVolume(_ n: Int, _ value: Double) {
        volumes[n] = value
        audio[n]?.volume = Float(value)
        let onAir = value > 0.02
        if deck(n)?.onAir != onAir { sim.setOnAir(n, onAir) }
        frame &+= 1
    }

    func toggleMasterTempo(_ n: Int) {
        if masterTempo.contains(n) { masterTempo.remove(n) } else { masterTempo.insert(n) }
        updateRate(n)
    }

    /// Makes the audio follow the deck: playing from the playhead, or stopped.
    private func syncAudio(_ n: Int) {
        guard let a = audio[n], a.file != nil, let d = sim.decks.first(where: { $0.number == n }) else { return }
        if d.playing {
            a.play(fromMs: sim.positionMs(of: n, at: now) ?? 0, rate: 1 + d.pitch / 100, masterTempo: masterTempo.contains(n))
        } else {
            a.stop()
        }
    }

    private func updateRate(_ n: Int) {
        guard let d = sim.decks.first(where: { $0.number == n }) else { return }
        audio[n]?.setRate(1 + d.pitch / 100, masterTempo: masterTempo.contains(n))
    }

    /// Follows the master's tempo with the pitch fader (tempo sync, not phase).
    private func applySync() {
        guard !syncing.isEmpty, let master = sim.decks.first(where: { $0.number == sim.masterDeck }),
              let masterBPM = master.track.bpm else { return }
        let target = masterBPM * (1 + master.pitch / 100)
        for n in syncing {
            guard let d = sim.decks.first(where: { $0.number == n }), let bpm = d.track.bpm, bpm > 0 else { continue }
            let pitch = (target / bpm - 1) * 100
            if abs(pitch - d.pitch) > 0.001 {
                sim.setPitch(n, pitch, at: now)
                updateRate(n)
            }
        }
    }

    // MARK: Network

    var interfaces: [NetworkInterface] { NetworkInterface.list() }

    private var currentInterface: NetworkInterface? {
        let all = NetworkInterface.list()
        return all.first { $0.name == interfaceName } ?? all.first
    }

    private func restartNetwork() {
        dbserver?.stop()
        dbserver = nil
        if listener >= 0 { close(listener); listener = -1 }
        error = nil
        peers = [:]
        peerSeen = [:]
        guard sending else { return }
        sender?.bind(to: currentInterface?.name)
        do {
            dbserver = try DBServerHost(device: UInt8(sim.decks.first?.number ?? 1))
            publishTracks()
        } catch {
            self.error = "dbserver: \(error.localizedDescription). La metadata no estará disponible (¿rekordbox abierto?)."
        }
        listenForPeers()
    }

    private func tick() {
        let time = now
        applySync()
        ticks &+= 1
        if sending, let iface = currentInterface, let sender {
            let broadcast = iface.broadcast ?? "255.255.255.255"
            // Keep-alives first, so listeners know our IP before they see a status.
            if ticks % 50 == 1 {
                let ip = iface.address.split(separator: ".").compactMap { UInt8($0) }
                let mac = NetworkInterface.mac(of: iface.name) ?? [0x02, 0x46, 0x54, 0x4E, 0, 0]
                for d in sim.decks {
                    var m = mac
                    m[5] = m[5] &+ UInt8(d.number) // a distinct MAC per player
                    sender.send(DJLink.keepAlive(name: sim.playerName, device: d.number, mac: m, ip: ip),
                                host: broadcast, port: DJLink.announcePort)
                }
            }
            for packet in sim.packets(at: time) {
                switch packet {
                case .status:
                    // Status about 5 times a second, like the players.
                    if ticks % 7 == 0 { sender.send(DJLink.encode(packet, name: sim.playerName), host: broadcast, port: DJLink.statusPort) }
                case .position, .beat:
                    sender.send(DJLink.encode(packet, name: sim.playerName), host: broadcast, port: DJLink.beatPort)
                case .announcement:
                    break
                }
            }
        }
        if ticks % 2 == 0 { frame &+= 1 }
        if ticks % 33 == 0 { expirePeers() }
    }

    private func expirePeers() {
        let cutoff = now - 5
        let stale = peerSeen.filter { $0.value < cutoff }.map(\.key)
        guard !stale.isEmpty else { return }
        for n in stale {
            peerSeen[n] = nil
            peers[n] = nil
        }
    }

    /// Listens on 50000 for other devices (Foton, mixers, real players) to show who's on the network.
    private func listenForPeers() {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = DJLink.announcePort.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else {
            close(fd)
            return
        }
        listener = fd
        let ownNumbers = Set(sim.decks.map(\.number))
        let ownIP = currentInterface?.address
        Thread.detachNewThread { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let n = recv(fd, &buffer, buffer.count, 0)
                guard n > 0 else { return } // closed
                guard case .announcement(let a)? = DJLink.parse(Array(buffer[0..<n])) else { continue }
                if a.ip == ownIP && ownNumbers.contains(a.number) { continue }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.listener == fd else { return }
                        self.peers[a.number] = "\(a.name) · \(a.ip)"
                        self.peerSeen[a.number] = self.now
                    }
                }
            }
        }
    }
}
