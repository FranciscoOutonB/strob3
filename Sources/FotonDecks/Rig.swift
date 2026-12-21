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

/// Up to four virtual players on the network (CDJ-3000 protocol, announced as "Foton Deck"): keep-alives, status, beats, precise position and a dbserver.
@MainActor @Observable
final class DeckRig {
    /// Name the virtual players announce on the network. Not a Pioneer model name: Foton Decks is not
    /// affiliated with AlphaTheta/Pioneer DJ, it only speaks the same protocol (see LEGAL.md).
    static let networkName = "Foton Deck"

    static let library: [LibraryTrack] = [
        LibraryTrack(id: 1001, title: "Acid Rain", artist: "STROB3 Decks", bpm: 128, seconds: 360),
        LibraryTrack(id: 1002, title: "Warehouse Tool", artist: "STROB3 Decks", bpm: 124, seconds: 420),
        LibraryTrack(id: 1003, title: "Peak Time Driver", artist: "STROB3 Decks", bpm: 132, seconds: 300),
        LibraryTrack(id: 1004, title: "Breaks Roller", artist: "STROB3 Decks", bpm: 136, seconds: 330),
        LibraryTrack(id: 1005, title: "Deep Hour", artist: "STROB3 Decks", bpm: 118, seconds: 480),
        LibraryTrack(id: 1006, title: "Trance Lift", artist: "STROB3 Decks", bpm: 138, seconds: 390),
        LibraryTrack(id: 1007, title: "Hard Groove", artist: "STROB3 Decks", bpm: 145, seconds: 280),
        LibraryTrack(id: 1008, title: "Minimal Loop", artist: "STROB3 Decks", bpm: 126, seconds: 540),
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
    /// Playlists from the USB's export.pdb.
    private(set) var playlists: [RekordboxPDB.Playlist] = []
    private(set) var libraryFromDatabase = false
    /// Cue point per deck (where CUE returns to).
    private(set) var cuePoints: [Int: Double] = [:]
    /// Decks with quantize off (cues and loops snap to the beat grid by default).
    private(set) var quantizeOff: Set<Int> = []
    /// Loop IN waiting for OUT.
    private(set) var loopIn: [Int: Double] = [:]
    /// Decks playing only while CUE is held (cue play).
    private(set) var previewing: Set<Int> = []
    /// Slip mode: after a loop, playback resumes where the track would have been.
    private(set) var slip: Set<Int> = []
    @ObservationIgnored private var slipAnchor: [Int: (ms: Double, time: Double)] = [:]
    /// Pitch before a nudge, restored when the nudge ends.
    @ObservationIgnored private var nudgeBase: [Int: Double] = [:]
    /// Decks in VINYL mode (CDJ default): touching the jog stops the track, play/pause start and brake like a turntable.
    private(set) var cdjMode: Set<Int> = []
    /// Synced decks that were nudged: tempo sync only.
    private(set) var bpmOnlySync: Set<Int> = []
    /// Seconds a turntable takes to stop (start is a third of it).
    var brakeSeconds = 0.6
    /// Decks held by a hand on the jog, and whether they were playing.
    @ObservationIgnored private var touched: [Int: Bool] = [:]
    @ObservationIgnored private var ramps: [Int: Ramp] = [:]

    struct Ramp {
        var from: Double
        var to: Double
        var start: Double
        var duration: Double
        /// Stop when the ramp ends (brake), restoring this pitch.
        var stopRestoring: Double?
    }

    /// One mixer channel's knobs.
    struct Channel: Equatable {
        var trim = 0.0      // dB
        var high = 0.0      // dB, −26 = kill
        var mid = 0.0
        var low = 0.0
        var filter = 0.0    // −1 low-pass … +1 high-pass
    }

    private(set) var channels: [Int: Channel] = [:]
    private(set) var masterLevel = 0.9

    func channel(_ n: Int) -> Channel { channels[n] ?? Channel() }

    func setChannel(_ n: Int, _ change: (inout Channel) -> Void) {
        var c = channel(n)
        change(&c)
        channels[n] = c
        audio[n]?.setTrim(c.trim)
        audio[n]?.setEQ(low: c.low, mid: c.mid, high: c.high)
        audio[n]?.setFilter(c.filter)
    }

    func setMasterLevel(_ value: Double) {
        masterLevel = value
        for a in audio.values { a.setMaster(value) }
    }

    /// Channel meter level (0…1+).
    func meterLevel(_ n: Int) -> Float {
        _ = frame
        return audio[n]?.level ?? 0
    }

    /// A virtual DJM (device 33) announces itself and reports which channels are on air.
    var mixerOnNetwork = UserDefaults.standard.bool(forKey: "mixerOnNetwork") {
        didSet { UserDefaults.standard.set(mixerOnNetwork, forKey: "mixerOnNetwork") }
    }

    /// Decks that stop sending to the network (to test how listeners cope).
    private(set) var offline: Set<Int> = []
    /// Crossfader −1 (A) … +1 (B), and each deck's side.
    private(set) var crossfader = 0.0
    private(set) var crossfaderAssign: [Int: CrossfaderSide] = [:]
    /// Deck the keyboard controls.
    var focusedDeck = 1
    /// Seconds shown by the zoomed waveform.
    var zoomSeconds = 6.0
    /// Tracks played, most recent last.
    private(set) var history: [AnalyzedTrack] = []
    /// The list the library shows right now (playlist, search, order): what "next track" walks.
    @ObservationIgnored var browseList: [AnalyzedTrack] = []
    /// The list each deck's track was loaded from.
    @ObservationIgnored private var deckLists: [Int: [AnalyzedTrack]] = [:]
    /// Decks that load and play the next track of their list when the current one ends.
    private(set) var autoNext: Set<Int> = []

    // Automix
    private(set) var automix = false
    private(set) var automixQueue: [AnalyzedTrack] = []
    private(set) var automixIndex = 0
    private(set) var automixStatus: String?
    @ObservationIgnored private var mixing: (from: Int, to: Int, start: Double, duration: Double, fromVolume: Double)?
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

    /// Audio output (Core Audio UID) per deck; nil = system default.
    private(set) var outputs: [Int: String] = (UserDefaults.standard.dictionary(forKey: "outputs") as? [String: String] ?? [:])
        .reduce(into: [:]) { result, item in if let n = Int(item.key) { result[n] = item.value } }
    @ObservationIgnored private var audio: [Int: DeckAudio] = [:]
    /// Controller mapping.
    @ObservationIgnored let midi = MIDIControl()
    @ObservationIgnored private(set) var sim: DJLinkSimulator
    @ObservationIgnored private var sender = UDPSender()
    @ObservationIgnored private var dbserver: DBServerHost?
    /// Sockets listening on 50000 (keep-alives), 50001 (beats, commands) and 50002 (status).
    @ObservationIgnored private var listeners: [Int32] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var peerSeen: [Int: Double] = [:]

    /// Tempo master role, shared with the rest of the network (handoff 0x26/0x27).
    private(set) var master = TempoMasterState(localMaster: 1)
    /// Other players heard on 50001/50002: their last status and beat.
    struct Remote {
        var ip: String
        var status: DJLink.Status?
        var beat: DJLink.Beat?
        var beatAt = 0.0
        var seen = 0.0
    }
    @ObservationIgnored private var remotes: [Int: Remote] = [:]
    /// When our master started handing over / when a remote master agreed to hand over to us.
    @ObservationIgnored private var yieldingSince: Double?
    /// Last control command received, for the status bar.
    private(set) var lastCommand: String?

    /// "Master: deck 1" / "Master: 3 (CDJ-3000)" and the last command, for the status bar.
    var masterSummary: String {
        _ = frame
        var text: String
        if let m = master.localMaster {
            text = "Master: deck \(m)" + (master.yieldingTo.map { " → cediendo a \($0)" } ?? "")
        } else if let r = master.remoteMaster {
            text = "Master: \(r) " + (remotes[r]?.status.map { "(\($0.name))" } ?? "(red)")
        } else {
            text = "Sin master"
        }
        if let r = master.requesting { text += " · deck \(r.deck) pide master a \(r.from)" }
        if let lastCommand { text += " · " + lastCommand }
        return text
    }

    var now: Double { ProcessInfo.processInfo.systemUptime }

    init() {
        sim = DJLinkSimulator(decks: [], master: 1)
        sim.playerName = DeckRig.networkName
        rebuildDecks()
        restartNetwork()
        midi.rig = self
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
        if let m = master.localMaster, !decks.contains(where: { $0.number == m }) { master.giveUp() }
        sim = DJLinkSimulator(decks: decks, master: master.localMaster ?? 0)
        deckNumbers = decks.map(\.number)
        sim.playerName = DeckRig.networkName
        for d in decks where overviews[d.number] == nil { overviews[d.number] = Overview(d.track) }
        for d in decks where audio[d.number] == nil {
            let deckAudio = DeckAudio(outputUID: outputs[d.number])
            deckAudio.setMaster(masterLevel)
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
        applyMasterState()
        publishTracks()
    }

    private func publishTracks() {
        for d in sim.decks { dbserver?.setTrack(d.track, id: d.rekordboxID) }
        frame &+= 1
    }

    /// Deck numbers only: views that don't animate (library, mixer layout) read this, so the 16 Hz
    /// position refresh doesn't redraw them.
    private(set) var deckNumbers: [Int] = []

    func deck(_ n: Int) -> DJLinkSimulator.Deck? { decks.first { $0.number == n } }

    func position(_ n: Int) -> Double {
        _ = frame
        return sim.positionMs(of: n, at: now) ?? 0
    }

    func togglePlay(_ n: Int) {
        guard let d = deck(n) else { return }
        // PLAY while holding CUE keeps playing when CUE is released.
        if previewing.remove(n) != nil {
            frame &+= 1
            return
        }
        // At the end of the track there's nothing left to play (a CDJ ignores PLAY there too).
        if !d.playing && ended(n) { return }
        if isVinyl(n) && brakeSeconds > 0 {
            if let ramp = ramps[n], ramp.stopRestoring != nil {
                // Play during a brake: spin back up from here.
                ramps[n] = Ramp(from: d.pitch, to: ramp.stopRestoring ?? 0, start: now, duration: brakeSeconds / 3)
                return
            }
            if d.playing {
                let base = ramps[n]?.to ?? d.pitch
                ramps[n] = Ramp(from: d.pitch, to: -100, start: now, duration: brakeSeconds, stopRestoring: base)
                return
            }
            let base = d.pitch
            sim.setPitch(n, -100, at: now)
            ramps[n] = Ramp(from: -100, to: base, start: now, duration: brakeSeconds / 3)
        }
        sim.setPlaying(n, !d.playing, at: now)
        if !d.playing {
            if syncing.contains(n) && ramps[n] == nil { alignPhase(n) }
            noteHistory(n)
        }
        syncAudio(n)
        frame &+= 1
    }

    // MARK: Vinyl

    func isVinyl(_ n: Int) -> Bool { !cdjMode.contains(n) }

    func toggleVinyl(_ n: Int) {
        if cdjMode.contains(n) { cdjMode.remove(n) } else { cdjMode.insert(n) }
    }

    /// Hand on the record: the track stops where it is.
    func touchJog(_ n: Int) {
        guard touched[n] == nil, let d = deck(n) else { return }
        touched[n] = d.playing
        if let ramp = ramps.removeValue(forKey: n) {
            sim.setPitch(n, ramp.stopRestoring ?? ramp.to, at: now)
            updateRate(n)
        }
        if d.playing {
            sim.setPlaying(n, false, at: now)
            syncAudio(n)
        }
        frame &+= 1
    }

    /// Hand off: plays on from wherever the record was moved to.
    func releaseJog(_ n: Int) {
        guard let wasPlaying = touched.removeValue(forKey: n) else { return }
        if wasPlaying { sim.setPlaying(n, true, at: now) }
        endScrub(n)
        frame &+= 1
    }

    /// Advances start/brake ramps.
    private func runRamps() {
        for (n, ramp) in ramps {
            let p = min(max((now - ramp.start) / ramp.duration, 0), 1)
            // Turntables slow down fast at first, then coast: ease-out.
            let eased = 1 - (1 - p) * (1 - p)
            sim.setPitch(n, ramp.from + (ramp.to - ramp.from) * eased, at: now)
            updateRate(n)
            guard p >= 1 else { continue }
            ramps[n] = nil
            if let restore = ramp.stopRestoring {
                sim.setPlaying(n, false, at: now)
                sim.setPitch(n, restore, at: now)
                syncAudio(n)
                updateRate(n)
            }
        }
    }

    /// CUE pressed: like `cue`, and while paused it also starts cue play until released.
    func cueDown(_ n: Int) {
        guard let d = deck(n) else { return }
        if d.playing {
            cue(n)
            return
        }
        cue(n) // sets the cue point here (or stays on it)
        previewing.insert(n)
        sim.setPlaying(n, true, at: now)
        syncAudio(n)
        frame &+= 1
    }

    /// CUE released: cue play ends back on the cue point.
    func cueUp(_ n: Int) {
        guard previewing.remove(n) != nil else { return }
        sim.setPlaying(n, false, at: now)
        sim.seek(n, toMs: Int(cuePoints[n] ?? 0), at: now)
        syncAudio(n)
        frame &+= 1
    }

    // MARK: Nudge, sync, slip

    /// Jog nudge: speeds up (positive) or slows down the deck while held; 0 ends it.
    func nudge(_ n: Int, _ percent: Double) {
        guard let d = deck(n) else { return }
        if percent != 0 {
            // Nudging a synced deck drops it to BPM sync: it keeps the tempo but no longer chases the beats.
            if syncing.contains(n) { bpmOnlySync.insert(n) }
            if nudgeBase[n] == nil { nudgeBase[n] = d.pitch }
            sim.setPitch(n, (nudgeBase[n] ?? 0) + percent, at: now)
        } else if let base = nudgeBase.removeValue(forKey: n) {
            sim.setPitch(n, base, at: now)
        }
        updateRate(n)
        frame &+= 1
    }

    /// Where the master is in its bar: our master deck from its beat grid, or another player's master from
    /// its last beat packet.
    private func masterPhase() -> (beatInBar: Int, fraction: Double)? {
        if let m = master.localMaster {
            guard let d = sim.decks.first(where: { $0.number == m }), let ms = sim.positionMs(of: m, at: now) else { return nil }
            let g = d.track.beatGrid
            guard let i = g.lastIndex(where: { Double($0.timeMs) <= ms }), i + 1 < g.count else { return nil }
            return (g[i].beatInBar, (ms - Double(g[i].timeMs)) / Double(g[i + 1].timeMs - g[i].timeMs))
        }
        guard let r = master.remoteMaster.flatMap({ remotes[$0] }), let beat = r.beat, now - r.beatAt < 2,
              beat.effectiveBPM > 0 else { return nil }
        let beats = (now - r.beatAt) * beat.effectiveBPM / 60
        return ((beat.beatInBar - 1 + Int(beats)) % 4 + 1, beats.truncatingRemainder(dividingBy: 1))
    }

    /// The master's tempo (BPM with pitch), local or from the network.
    func masterBPM() -> Double? {
        if let m = master.localMaster {
            guard let d = sim.decks.first(where: { $0.number == m }) else { return nil }
            return d.track.bpm.map { $0 * (1 + d.pitch / 100) }
        }
        guard let r = master.remoteMaster.flatMap({ remotes[$0] }) else { return nil }
        if let beat = r.beat, now - r.beatAt < 2 { return beat.effectiveBPM }
        return r.status?.effectiveBPM
    }

    /// Moves the deck so its beat (and beat in the bar) lines up with the master's. With `toleranceMs`, only
    /// when it's further off than that (continuous correction against another player).
    func alignPhase(_ n: Int, toleranceMs: Double = 0) {
        guard n != master.localMaster, let phase = masterPhase(),
              let d = sim.decks.first(where: { $0.number == n }), let ms = sim.positionMs(of: n, at: now) else { return }
        let g = d.track.beatGrid
        guard g.count > 1, let j = g.lastIndex(where: { Double($0.timeMs) <= ms }) else { return }
        // The nearest beat with the same place in the bar.
        let candidates = g.indices.filter { abs($0 - j) <= 4 && g[$0].beatInBar == phase.beatInBar && $0 + 1 < g.count }
        guard let k = candidates.min(by: { abs($0 - j) < abs($1 - j) }) else { return }
        let target = Double(g[k].timeMs) + phase.fraction * Double(g[k + 1].timeMs - g[k].timeMs)
        guard abs(target - ms) > toleranceMs else { return }
        sim.seek(n, toMs: Int(target), at: now)
        if toleranceMs > 0 { syncAudio(n) }
    }

    /// Beat offset of a deck against the master (−0.5…0.5), for the phase meter.
    func phaseOffset(_ n: Int) -> Double? {
        guard n != master.localMaster, let d = deck(n), d.playing, let m = masterPhase() else { return nil }
        let ms = sim.positionMs(of: n, at: now) ?? 0
        let g = d.track.beatGrid
        guard let i = g.lastIndex(where: { Double($0.timeMs) <= ms }), i + 1 < g.count else { return nil }
        var diff = (ms - Double(g[i].timeMs)) / Double(g[i + 1].timeMs - g[i].timeMs) - m.fraction
        if diff > 0.5 { diff -= 1 }
        if diff < -0.5 { diff += 1 }
        return diff
    }

    func toggleSlip(_ n: Int) {
        if slip.contains(n) { slip.remove(n) } else { slip.insert(n) }
    }

    /// Remembers where the track is when a loop starts, for slip mode.
    private func anchorSlip(_ n: Int) {
        guard slip.contains(n) else { return }
        slipAnchor[n] = (position(n), now)
    }

    /// Where the track would be without the loop.
    private func slipPosition(_ n: Int) -> Double? {
        guard let anchor = slipAnchor[n], let d = sim.decks.first(where: { $0.number == n }) else { return nil }
        return anchor.ms + (now - anchor.time) * 1000 * (1 + d.pitch / 100)
    }

    func toggleOffline(_ n: Int) {
        if offline.contains(n) { offline.remove(n) } else { offline.insert(n) }
    }

    // MARK: Mixer

    enum CrossfaderSide: String, CaseIterable { case a = "A", thru = "THRU", b = "B" }

    func setCrossfader(_ value: Double) {
        crossfader = min(max(value, -1), 1)
        for d in sim.decks { applyMix(d.number) }
        frame &+= 1
    }

    func setAssign(_ n: Int, _ side: CrossfaderSide) {
        crossfaderAssign[n] = side
        applyMix(n)
        frame &+= 1
    }

    /// Channel fader × crossfader: the audio volume, and "on air" when it's audible.
    func outputLevel(_ n: Int) -> Double {
        let channel = volumes[n] ?? 0
        let gain: Double
        switch crossfaderAssign[n] ?? .thru {
        case .thru: gain = 1
        case .a: gain = crossfader <= 0 ? 1 : 1 - crossfader
        case .b: gain = crossfader >= 0 ? 1 : 1 + crossfader
        }
        return channel * gain
    }

    private func applyMix(_ n: Int) {
        let level = outputLevel(n)
        audio[n]?.volume = Float(level)
        let onAir = level > 0.02
        if sim.decks.first(where: { $0.number == n })?.onAir != onAir { sim.setOnAir(n, onAir) }
    }

    // MARK: End of track, next track

    /// The playhead reached the end of the track.
    func ended(_ n: Int) -> Bool {
        guard let d = deck(n), d.track.durationSeconds > 0 else { return false }
        return !d.reverse && position(n) >= Double(d.track.durationSeconds * 1000) - 40
    }

    /// Like a CDJ, a track that reaches its end stops there (so another can be dropped on the deck without
    /// closing its fader), and with AUTO the next track of the list loads and plays.
    private func stopAtEnd() {
        for d in sim.decks where d.playing && !d.looping && touched[d.number] == nil && ended(d.number) {
            let n = d.number
            ramps[n] = nil
            sim.setPlaying(n, false, at: now)
            syncAudio(n)
            frame &+= 1
            unsolicitedHandoff()
            if autoNext.contains(n), !automix { loadNext(n, play: true) }
        }
    }

    func toggleAutoNext(_ n: Int) {
        if autoNext.contains(n) { autoNext.remove(n) } else { autoNext.insert(n) }
    }

    /// The track after the deck's current one in the list it came from (or the library's current list).
    func nextTrack(_ n: Int) -> AnalyzedTrack? {
        let list = deckLists[n] ?? (browseList.isEmpty ? library : browseList)
        let start = sources[n].flatMap { current in list.firstIndex { $0.id == current.id } }.map { $0 + 1 } ?? 0
        return list[min(start, list.count)...].first { $0.available && $0.id != sources[n]?.id }
    }

    /// ⏭: loads the next track of the list (and plays it if asked, or if the deck was playing).
    func loadNext(_ n: Int, play: Bool? = nil) {
        guard let next = nextTrack(n) else {
            libraryMessage = "No hay siguiente canción en la lista del deck \(n)"
            return
        }
        if deckLists[n] == nil { deckLists[n] = browseList.isEmpty ? library : browseList }
        let list = deckLists[n]
        let wasPlaying = deck(n)?.playing == true
        if wasPlaying {
            sim.setPlaying(n, false, at: now)
            syncAudio(n)
        }
        load(n, next) { [weak self] in
            guard let self else { return }
            self.deckLists[n] = list
            if play ?? wasPlaying { self.togglePlay(n) }
        }
    }

    // MARK: History and automix

    private func noteHistory(_ n: Int) {
        guard let track = sources[n], history.last?.id != track.id else { return }
        history.append(track)
    }

    /// Plays `queue` in order from `start`, mixing each track into the next on the other deck.
    func startAutomix(_ list: [AnalyzedTrack], from first: Int = 0) {
        // Songs without their file can't play: skip them.
        let queue = list.enumerated().filter { $0.offset >= first && $0.element.available }.map(\.element)
        let start = 0
        guard sim.decks.count >= 2, !queue.isEmpty else {
            automixStatus = sim.decks.count < 2 ? "Automix necesita 2 decks" : "La lista está vacía"
            return
        }
        automixQueue = queue
        automixIndex = start
        automix = true
        mixing = nil
        let playing = sim.decks.first { $0.playing && $0.onAir }
        if playing == nil {
            // Nothing playing: start the first track on deck 1.
            let n = sim.decks[0].number
            load(n, queue[start]) { [weak self] in
                guard let self else { return }
                self.setVolume(n, 1)
                self.setMaster(n)
                self.togglePlay(n)
                self.automixIndex = start + 1
            }
        }
        automixStatus = "Automix: \(queue.count) canciones"
    }

    func stopAutomix() {
        automix = false
        mixing = nil
        automixStatus = nil
    }

    private func automixStep() {
        guard automix, sim.decks.count >= 2 else { return }
        if let mix = mixing {
            let p = min(max((now - mix.start) / mix.duration, 0), 1)
            // Equal-ish power: the new deck comes in first, the old one leaves at the end.
            volumes[mix.to] = min(1, p * 2)
            volumes[mix.from] = mix.fromVolume * min(1, (1 - p) * 2)
            applyMix(mix.to)
            applyMix(mix.from)
            if p >= 1 {
                sim.setPlaying(mix.from, false, at: now)
                syncAudio(mix.from)
                setMaster(mix.to)
                syncing.remove(mix.to)
                mixing = nil
                automixStatus = "Automix: sonando \(deck(mix.to)?.track.title ?? "")"
            }
            frame &+= 1
            return
        }
        guard let current = sim.decks.first(where: { $0.playing && $0.onAir }),
              let next = sim.decks.first(where: { $0.number != current.number }) else { return }
        // Preload the next track on the other deck.
        if automixIndex < automixQueue.count, sources[next.number]?.id != automixQueue[automixIndex].id,
           !loading.contains(next.number), !next.playing {
            load(next.number, automixQueue[automixIndex])
            return
        }
        guard automixIndex < automixQueue.count, sources[next.number]?.id == automixQueue[automixIndex].id,
              let bpm = current.track.bpm, bpm > 0 else {
            if automixIndex >= automixQueue.count && !current.playing { stopAutomix() }
            return
        }
        // Mix over 32 beats, starting at the outro or 32 beats before the end.
        let duration = 32 * 60_000 / (bpm * (1 + current.pitch / 100)) / 1000
        let ms = position(current.number)
        let length = Double(current.track.durationSeconds * 1000)
        let outro = current.track.structure?.phrases.last { $0.kind == .outro }.map { Double($0.startMs) }
        let mixAt = min(outro ?? .infinity, length - duration * 1000 - 2000)
        guard ms >= mixAt else { return }
        if sim.masterDeck != current.number { setMaster(current.number) }
        setVolume(next.number, 0)
        syncing.insert(next.number)
        applySync()
        alignPhase(next.number)
        sim.setPlaying(next.number, true, at: now)
        syncAudio(next.number)
        noteHistory(next.number)
        mixing = (current.number, next.number, now, duration, volumes[current.number] ?? 1)
        automixIndex += 1
        automixStatus = "Automix: mezclando a \(next.track.title)"
    }
    /// CUE like a CDJ: while playing, back to the cue point and pause; while paused, set the cue point here.
    func cue(_ n: Int) {
        guard let d = deck(n) else { return }
        let ms = position(n)
        if d.playing {
            sim.setPlaying(n, false, at: now)
            sim.seek(n, toMs: Int(cuePoints[n] ?? 0), at: now)
            exitLoopIfOutside(n)
        } else {
            let point = quantized(n, ms)
            cuePoints[n] = point
            sim.setCuePoint(n, point)
            sim.seek(n, toMs: Int(point), at: now)
        }
        syncAudio(n)
        frame &+= 1
    }

    // MARK: Cues

    /// Default colors of pads A–H.
    static let padColors: [[UInt8]] = [[48, 210, 60], [48, 140, 255], [255, 60, 60], [255, 150, 30],
                                       [200, 60, 255], [255, 220, 40], [40, 220, 220], [255, 90, 180]]

    func quantize(_ n: Int) -> Bool { !quantizeOff.contains(n) }

    func toggleQuantize(_ n: Int) {
        if quantizeOff.contains(n) { quantizeOff.remove(n) } else { quantizeOff.insert(n) }
    }

    /// Snaps to the nearest beat when quantize is on.
    private func quantized(_ n: Int, _ ms: Double) -> Double {
        guard quantize(n), let d = deck(n), !d.track.beatGrid.isEmpty else { return ms }
        return Double(snapToBeat(d, Int(ms)))
    }

    func hotCue(_ n: Int, pad: Int) -> DJCue? {
        deck(n)?.track.cues.first { $0.hotCue == pad }
    }

    /// Pad A–H: jumps to its hot cue (looping if it's a loop cue), or stores one here when empty.
    func pressPad(_ n: Int, _ pad: Int) {
        guard let d = deck(n) else { return }
        if let cue = hotCue(n, pad: pad) {
            jump(n, to: cue)
            return
        }
        var cue = DJCue(hotCue: pad, isLoop: false, positionMs: Int(quantized(n, position(n))),
                        color: Self.padColors[(pad - 1) % Self.padColors.count])
        if d.looping, let start = d.loopStartMs, let end = d.loopEndMs {
            cue.isLoop = true
            cue.positionMs = Int(start)
            cue.loopEndMs = Int(end)
        }
        setCues(n, d.track.cues.filter { $0.hotCue != pad } + [cue])
    }

    func jump(_ n: Int, to cue: DJCue) {
        if cue.isLoop, let end = cue.loopEndMs {
            sim.setLoop(n, startMs: Double(cue.positionMs), endMs: Double(end), active: true, at: now)
        }
        sim.seek(n, toMs: cue.positionMs, at: now)
        if !cue.isLoop { exitLoopIfOutside(n) }
        if !(deck(n)?.playing ?? false) { cuePoints[n] = Double(cue.positionMs) }
        syncAudio(n)
        frame &+= 1
    }

    /// MEMORY: stores the cue point (or the active loop) as a memory cue.
    func storeMemory(_ n: Int) {
        guard let d = deck(n) else { return }
        var cue = DJCue(hotCue: 0, isLoop: false, positionMs: Int(cuePoints[n] ?? quantized(n, position(n))))
        if d.looping, let start = d.loopStartMs, let end = d.loopEndMs {
            cue = DJCue(hotCue: 0, isLoop: true, positionMs: Int(start), loopEndMs: Int(end))
        }
        guard !d.track.cues.contains(where: { $0.hotCue == 0 && $0.positionMs == cue.positionMs }) else { return }
        setCues(n, d.track.cues + [cue])
    }

    /// Previous / next memory cue (−1 / +1) from the playhead.
    func stepMemory(_ n: Int, _ direction: Int) {
        guard let d = deck(n) else { return }
        let ms = position(n)
        let memories = d.track.cues.filter { $0.hotCue == 0 }.sorted { $0.positionMs < $1.positionMs }
        let target = direction < 0 ? memories.last { Double($0.positionMs) < ms - 300 } : memories.first { Double($0.positionMs) > ms + 50 }
        if let target { jump(n, to: target) }
    }

    func deleteCue(_ n: Int, _ cue: DJCue) {
        guard let d = deck(n) else { return }
        setCues(n, d.track.cues.filter { $0 != cue })
    }

    func updateCue(_ n: Int, _ cue: DJCue, _ change: (inout DJCue) -> Void) {
        guard let d = deck(n), let i = d.track.cues.firstIndex(of: cue) else { return }
        var cues = d.track.cues
        change(&cues[i])
        setCues(n, cues)
    }

    /// Updates a deck's cues everywhere: deck, dbserver (so the network sees them) and the saved file.
    private func setCues(_ n: Int, _ cues: [DJCue]) {
        sim.setCues(n, cues)
        publishTracks()
        if let d = deck(n), sources[n] != nil { CueStore.save(cues, id: d.rekordboxID) }
    }

    // MARK: Loops

    func setLoopIn(_ n: Int) {
        loopIn[n] = quantized(n, position(n))
        frame &+= 1
    }

    func setLoopOut(_ n: Int) {
        let start = loopIn[n] ?? deck(n)?.loopStartMs
        guard let start else { return }
        let end = quantized(n, position(n))
        guard end > start + 20 else { return }
        anchorSlip(n)
        sim.setLoop(n, startMs: start, endMs: end, active: true, at: now)
        loopIn[n] = nil
        syncAudio(n)
        frame &+= 1
    }

    /// Beat loop of `beats` beats from the current beat.
    func beatLoop(_ n: Int, beats: Double) {
        guard let d = deck(n), let bpm = d.track.bpm, bpm > 0 else { return }
        let ms = position(n)
        let grid = d.track.beatGrid
        let start = quantize(n) ? Double(grid.last { Double($0.timeMs) <= ms + 5 }?.timeMs ?? Int(ms)) : ms
        if !d.looping { anchorSlip(n) }
        sim.setLoop(n, startMs: start, endMs: start + beats * 60_000 / bpm, active: true, at: now)
        syncAudio(n)
        frame &+= 1
    }

    /// Halves (0.5) or doubles (2) the loop length.
    func resizeLoop(_ n: Int, _ factor: Double) {
        guard let d = deck(n), let start = d.loopStartMs, let end = d.loopEndMs else { return }
        let length = (end - start) * factor
        guard length >= 20 else { return }
        sim.setLoop(n, startMs: start, endMs: start + length, active: d.looping, at: now)
        syncAudio(n)
        frame &+= 1
    }

    /// RELOOP/EXIT: leaves an active loop, or goes back into the last one.
    func reloopExit(_ n: Int) {
        guard let d = deck(n), let start = d.loopStartMs else { return }
        if d.looping {
            sim.setLoop(n, startMs: start, endMs: d.loopEndMs, active: false, at: now)
            if let resume = slipPosition(n) { sim.seek(n, toMs: Int(resume), at: now) }
            slipAnchor[n] = nil
        } else {
            anchorSlip(n)
            sim.setLoop(n, startMs: start, endMs: d.loopEndMs, active: true, at: now)
            sim.seek(n, toMs: Int(start), at: now)
        }
        syncAudio(n)
        frame &+= 1
    }

    /// Jumping out of the loop region leaves the loop.
    private func exitLoopIfOutside(_ n: Int) {
        guard let d = sim.decks.first(where: { $0.number == n }), d.looping,
              let start = d.loopStartMs, let end = d.loopEndMs else { return }
        let ms = sim.positionMs(of: n, at: now) ?? 0
        if ms < start || ms >= end { sim.setLoop(n, startMs: start, endMs: end, active: false, at: now) }
    }

    /// Moves the playhead freely (jog search while paused), without snapping to the beat.
    func scrub(_ n: Int, toMs ms: Double) {
        guard let d = deck(n) else { return }
        let length = Double(d.track.durationSeconds * 1000)
        let target = min(max(ms, 0), length)
        sim.seek(n, toMs: Int(target), at: now)
        // You hear the record move: the audio chases the hand, forwards or backwards.
        audio[n]?.scratch(toMs: target)
        frame &+= 1
    }

    /// The hand lets go of the jog (or the search ends).
    func endScrub(_ n: Int) {
        audio[n]?.scratch(toMs: nil)
        syncAudio(n)
    }

    func seek(_ n: Int, fraction: Double) {
        guard let d = deck(n) else { return }
        let ms = Int(Double(d.track.durationSeconds * 1000) * min(max(fraction, 0), 1))
        sim.seek(n, toMs: snapToBeat(d, ms), at: now)
        exitLoopIfOutside(n)
        syncAudio(n)
        frame &+= 1
    }

    /// Beat jump by `beats` (negative goes back), keeping the beat phase.
    func jump(_ n: Int, beats: Int) {
        guard let d = deck(n), let bpm = d.track.bpm, bpm > 0 else { return }
        let ms = position(n) + Double(beats) * 60_000 / bpm
        let length = Double(d.track.durationSeconds * 1000)
        sim.seek(n, toMs: Int(min(max(ms, 0), length)), at: now)
        exitLoopIfOutside(n)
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

    /// MASTER: becomes tempo master at once, or asks the network's master to hand the role over.
    func setMaster(_ n: Int) {
        send(master.request(n))
        applyMasterState()
        frame &+= 1
    }

    func toggleSync(_ n: Int) { setSync(n, !syncing.contains(n)) }

    func setSync(_ n: Int, _ on: Bool) {
        bpmOnlySync.remove(n)
        if !on {
            syncing.remove(n)
        } else if n != master.localMaster {
            syncing.insert(n)
            applySync()
            alignPhase(n)
            syncAudio(n)
        }
        frame &+= 1
    }

    /// Mirrors the master state into what the decks report.
    private func applyMasterState() {
        sim.masterDeck = master.localMaster ?? 0
        sim.masterHandoffTo = master.yieldingTo
        sim.syncNumber = master.syncNumber
        if let m = master.localMaster {
            syncing.remove(m)
            bpmOnlySync.remove(m)
        }
    }

    // MARK: Key

    /// Key shift in semitones (−12…12), applied to the sound and reported as the CDJ-3000 does.
    func setKeyShift(_ n: Int, _ semitones: Int) {
        sim.update(n) { $0.keyShift = min(max(semitones, -12), 12) }
        updateRate(n)
        frame &+= 1
    }

    /// The key a deck sounds in right now (tempo and key shift included).
    func playingKey(_ n: Int) -> DJKey? {
        guard let d = deck(n), let key = DJKey(name: d.track.key) else { return nil }
        return key.atTempo(pitch: d.pitch, masterTempo: masterTempo.contains(n)).shifted(by: d.keyShift)
    }

    /// The master's key: our master deck, or the key the network's master reports.
    func masterKey() -> DJKey? {
        if let m = master.localMaster { return playingKey(m) }
        guard let s = master.remoteMaster.flatMap({ remotes[$0]?.status }), let key = s.key else { return nil }
        return key.shifted(by: s.keyShiftCents / 100)
    }

    /// KEY SYNC: shifts the key so it matches the master's (or its relative major/minor).
    func keySync(_ n: Int) {
        guard n != master.localMaster, let d = deck(n), let target = masterKey(),
              let own = DJKey(name: d.track.key)?.atTempo(pitch: d.pitch, masterTempo: masterTempo.contains(n)) else { return }
        setKeyShift(n, own.keySyncShift(to: target))
    }

    func setOnAir(_ n: Int, _ on: Bool) {
        setVolume(n, on ? max(volumes[n] ?? 1, 0.8) : 0)
    }

    func load(_ n: Int, _ entry: LibraryTrack) {
        let track = entry.metadata()
        sources[n] = nil
        let deckAudio = audio[n]
        Task { try? await deckAudio?.load(nil) }
        sim.load(n, track: track, rekordboxID: entry.id, at: now)
        cuePoints[n] = Double(track.cues.first { $0.hotCue == 0 }?.positionMs ?? 0)
        sim.setCuePoint(n, cuePoints[n])
        loopIn[n] = nil
        overviews[n] = Overview(track)
        publishTracks()
    }

    // MARK: Real tracks

    /// Loads a rekordbox-analysed track: analysis for the network, audio to listen to.
    func load(_ n: Int, _ track: AnalyzedTrack, then done: (() -> Void)? = nil) {
        guard !loading.contains(n) else { return }
        guard FileManager.default.fileExists(atPath: track.audio.path) else {
            libraryMessage = "No se encuentra el archivo de «\(track.title)»: \(track.audio.path)"
            return
        }
        loading.insert(n)
        if browseList.contains(where: { $0.id == track.id }) { deckLists[n] = browseList }
        Task {
            defer { loading.remove(n) }
            var metadata = await Task.detached { track.metadata() }.value
            await Self.readTags(track.audio, into: &metadata)
            do {
                try await audio[n]?.load(track.audio)
            } catch {
                libraryMessage = "No se pudo abrir el audio de «\(metadata.title)»: \(error.localizedDescription)"
                return
            }
            if let ms = audio[n]?.lengthMs { metadata.durationSeconds = ms / 1000 }
            if let saved = CueStore.load(id: track.rekordboxID) { metadata.cues = saved }
            sources[n] = track
            sim.load(n, track: metadata, rekordboxID: track.rekordboxID, at: now)
            loopIn[n] = nil
            // Auto-cue: start at the first memory cue, or the first beat.
            let start = metadata.cues.filter { $0.hotCue == 0 }.map(\.positionMs).min() ?? metadata.beatGrid.first?.timeMs ?? 0
            cuePoints[n] = Double(start)
            sim.setCuePoint(n, Double(start))
            sim.seek(n, toMs: start, at: now)
            applyMix(n)
            done?()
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
            case .commonKeyArtwork?:
                if t.artwork == nil, let data = try? await item.load(.dataValue) {
                    t.artwork = data
                    t.artworkID = t.artworkID ?? Int(UInt32(truncatingIfNeeded: url.path.hashValue) & 0x7FFF_FFFF) | 1
                }
            default:
                if item.identifier == .id3MetadataInitialKey {
                    t.key = value
                }
            }
        }
    }

    /// A file dropped on a deck (from the library or Finder). Returns why it couldn't load, or nil when it does.
    func loadDropped(_ n: Int, _ url: URL) -> String? {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard let track = library.first(where: { $0.audio.standardizedFileURL.resolvingSymlinksInPath().path == path }) else {
            return library.isEmpty
                ? "Primero carga la librería (USB o rekordbox)"
                : "«\(url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent)» no está en la librería: solo canciones analizadas con rekordbox"
        }
        if deck(n)?.playing == true, deck(n)?.onAir == true, !ended(n) {
            return "El deck \(n) está sonando al aire: páusalo o baja su fader"
        }
        guard track.available else { return "Falta el archivo de «\(track.title)»" }
        load(n, track)
        return nil
    }

    func scanLibrary(_ folder: URL) {
        scanning = true
        libraryMessage = nil
        libraryFolder = folder.path
        Task {
            let found = await Task.detached { RekordboxLibrary.load(folder) }.value
            library = found.tracks
            playlists = found.playlists
            libraryFromDatabase = found.fromDatabase
            scanning = false
            libraryMessage = found.tracks.isEmpty ? "No se encontraron canciones analizadas en \(folder.path)" : nil
        }
    }

    func setVolume(_ n: Int, _ value: Double) {
        volumes[n] = value
        applyMix(n)
        frame &+= 1
    }

    func setOutput(_ n: Int, _ uid: String?) {
        outputs[n] = uid
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: outputs.map { (String($0.key), $0.value) }), forKey: "outputs")
        audio[n]?.setOutput(uid)
        syncAudio(n)
    }

    func toggleMasterTempo(_ n: Int) {
        if masterTempo.contains(n) { masterTempo.remove(n) } else { masterTempo.insert(n) }
        updateRate(n)
    }

    /// Makes the audio follow the deck. `snap` jumps at once (play, seek, cue); otherwise it eases into place.
    private func syncAudio(_ n: Int, snap: Bool = true) {
        guard let a = audio[n], a.isLoaded, let d = sim.decks.first(where: { $0.number == n }) else { return }
        let loop = d.looping ? d.loopStartMs.flatMap { s in d.loopEndMs.map { (s, $0) } } : nil
        a.follow(ms: sim.positionMs(of: n, at: now) ?? 0, rate: (d.reverse ? -1 : 1) * (1 + d.pitch / 100),
                 playing: d.playing, loop: loop, snap: snap, masterTempo: masterTempo.contains(n), keyShiftCents: d.keyShift * 100)
    }

    private func updateRate(_ n: Int) {
        syncAudio(n, snap: false)
    }

    /// Beat jump size per deck, in beats.
    private(set) var jumpBeats: [Int: Double] = [:]
    @ObservationIgnored private var rollAnchor: [Int: (ms: Double, time: Double)] = [:]

    func setJumpBeats(_ n: Int, _ beats: Double) {
        jumpBeats[n] = beats
    }

    /// Loop roll: a beat loop while held; on release the track carries on where it would have been.
    func roll(_ n: Int, beats: Double?) {
        if let beats {
            if rollAnchor[n] == nil { rollAnchor[n] = (position(n), now) }
            beatLoop(n, beats: beats)
            return
        }
        guard let anchor = rollAnchor.removeValue(forKey: n), let d = deck(n) else { return }
        sim.setLoop(n, startMs: d.loopStartMs, endMs: d.loopEndMs, active: false, at: now)
        let speed = (d.reverse ? -1 : 1) * (1 + d.pitch / 100)
        sim.seek(n, toMs: Int(anchor.ms + (now - anchor.time) * 1000 * speed), at: now)
        syncAudio(n)
        frame &+= 1
    }

    func toggleReverse(_ n: Int) {
        guard let d = deck(n) else { return }
        sim.setReverse(n, !d.reverse, at: now)
        syncAudio(n, snap: false)
        frame &+= 1
    }

    /// Follows the master's tempo with the pitch fader (tempo sync, not phase).
    private func applySync() {
        guard !syncing.isEmpty, let target = masterBPM(), target > 0 else { return }
        for n in syncing where nudgeBase[n] == nil && ramps[n] == nil {
            guard let d = sim.decks.first(where: { $0.number == n }), let bpm = d.track.bpm, bpm > 0 else { continue }
            // Within the tempo range, like the fader (WIDE allows anything).
            let pitch = min(max((target / bpm - 1) * 100, -pitchRange), pitchRange)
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
        for fd in listeners { close(fd) }
        listeners = []
        error = nil
        peers = [:]
        peerSeen = [:]
        for n in remotes.keys { master.forget(n) }
        remotes = [:]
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

    /// Flags the decks report in their status packets, from the rig's state.
    private func publishFlags() {
        for d in sim.decks {
            let n = d.number
            let fader = nudgeBase[n] ?? ramps[n].map { $0.stopRestoring ?? $0.to }
            sim.update(n) {
                $0.synced = syncing.contains(n)
                $0.bpmSyncOnly = bpmOnlySync.contains(n)
                $0.vinyl = isVinyl(n)
                $0.slip = slip.contains(n)
                $0.masterTempo = masterTempo.contains(n)
                $0.faderPitch = fader
                $0.jogHeld = touched[n] == true
                $0.cuePlaying = previewing.contains(n)
            }
        }
    }

    /// A master that stops (paused or at the end of the track) hands the role on: to one of our playing decks at once,
    /// or to a synced, playing player on the network through M_h.
    private func unsolicitedHandoff() {
        guard let m = master.localMaster, let d = sim.decks.first(where: { $0.number == m }), !d.playing, touched[m] == nil else { return }
        // Ours first: synced and on air, then on air, then any deck that's playing.
        let playing = sim.decks.filter { $0.playing && $0.number != m }
        if let next = playing.first(where: { syncing.contains($0.number) && $0.onAir })
            ?? playing.first(where: { $0.onAir }) ?? playing.first {
            setMaster(next.number)
        } else if master.yieldingTo == nil,
                  let other = remotes.values.compactMap(\.status).first(where: { $0.isPlaying && $0.isSynced }) {
            master.offer(to: other.device)
            yieldingSince = now
            applyMasterState()
        }
    }

    private func send(_ outgoing: [TempoMasterState.Outgoing]) {
        guard sending, let sender else { return }
        for o in outgoing {
            switch o {
            case .request(let from, let to):
                guard let ip = remotes[to]?.ip else { continue }
                sender.send(DJLink.encode(.masterHandoffRequest(from: from), name: sim.playerName), host: ip, port: DJLink.beatPort)
            case .response(let from, let to):
                guard let ip = remotes[to]?.ip else { continue }
                sender.send(DJLink.encode(.masterHandoffResponse(from: from, yielded: true), name: sim.playerName),
                            host: ip, port: DJLink.beatPort)
            }
        }
    }

    /// A packet from another device on 50001/50002.
    private func receive(_ bytes: [UInt8], from ip: String) {
        let ownIP = currentInterface?.address
        let device = bytes.count > 0x21 ? Int(bytes[0x21]) : 0
        let ours = Set(sim.decks.map(\.number))
        if ip == ownIP && (ours.contains(device) || device == DJLink.mixerDevice) { return }
        if let control = DJLink.parseControl(bytes) {
            handle(control, from: ip)
            return
        }
        switch DJLink.parse(bytes) {
        case .status(let s)?:
            guard (1...6).contains(s.device) else { return }
            remotes[s.device, default: Remote(ip: ip)].status = s
            remotes[s.device]?.ip = ip
            remotes[s.device]?.seen = now
            let before = master
            master.receiveStatus(device: s.device, isMaster: s.isMaster, handoffTo: s.masterHandoffTo,
                                 syncNumber: s.syncNumber, ours: ours)
            if master != before {
                applyMasterState()
                frame &+= 1
            }
        case .beat(let b)?:
            guard (1...6).contains(b.device) else { return }
            remotes[b.device, default: Remote(ip: ip)].beat = b
            remotes[b.device]?.beatAt = now
            remotes[b.device]?.seen = now
            // Synced decks follow the network's master beat by beat.
            if b.device == master.remoteMaster {
                applySync()
                for n in syncing where !bpmOnlySync.contains(n) && nudgeBase[n] == nil && ramps[n] == nil
                    && touched[n] == nil && deck(n)?.playing == true {
                    alignPhase(n, toleranceMs: 12)
                }
            }
        default:
            break
        }
    }

    /// Sync / master commands. Our decks share one address, so a command meant for "the player at this IP"
    /// goes to the focused deck (handoff requests go to whichever deck is master).
    private func handle(_ control: DJLinkControl, from ip: String) {
        let target = deck(focusedDeck) != nil ? focusedDeck : (sim.decks.first?.number ?? 1)
        let sender: Int
        switch control {
        case .syncMode(let from, _), .becomeMaster(let from), .masterHandoffRequest(let from): sender = from
        case .masterHandoffResponse(let from, _): sender = from
        }
        remotes[sender, default: Remote(ip: ip)].ip = ip
        remotes[sender]?.seen = now
        switch control {
        case .masterHandoffRequest(let from):
            let out = master.receiveRequest(from: from)
            lastCommand = out.isEmpty ? "Pedido de master de \(from) ignorado (no somos master)"
                : "El deck \(master.localMaster ?? 0) cede el master a \(from)"
            send(out)
            if !out.isEmpty { yieldingSince = now }
        case .masterHandoffResponse(let from, let yielded):
            master.receiveResponse(from: from, yielded: yielded)
            // It agreed: report master now. It will see our flag and let go (we may not get its status:
            // other apps on this Mac can take the unicast copies).
            if let y = master.yieldedFrom { master.takeOver(y.deck) }
            lastCommand = yielded ? "\(from) acepta ceder el master" : "\(from) no cede el master"
        case .syncMode(let from, let on):
            setSync(target, on)
            lastCommand = "\(from): sync \(on ? "on" : "off") en el deck \(target)"
        case .becomeMaster(let from):
            setMaster(target)
            lastCommand = "\(from): deck \(target) a master"
        }
        applyMasterState()
        frame &+= 1
    }

    private func tick() {
        let time = now
        applySync()
        if !ramps.isEmpty { runRamps() }
        // Before the audio is re-anchored: the timeline clamps at the end, so a deck left playing there would
        // keep pulling its audio back to the last instant (it stutters).
        stopAtEnd()
        // Keep each deck's audio on its timeline (drift between the audio clock and ours is corrected gently).
        if ticks % 3 == 0 {
            for d in sim.decks where d.playing && touched[d.number] == nil { syncAudio(d.number, snap: false) }
        }
        if ticks % 10 == 0 { automixStep() }
        if ticks % 10 == 5 { unsolicitedHandoff() }
        // A handoff whose new master we never hear asserting itself: after 2 s, assume it did.
        if let since = yieldingSince {
            if master.yieldingTo == nil { yieldingSince = nil }
            else if now - since > 2, let to = master.yieldingTo {
                master.handedOver(to: to)
                yieldingSince = nil
                applyMasterState()
            }
        }
        publishFlags()
        ticks &+= 1
        if sending, let iface = currentInterface, let sender {
            let broadcast = iface.broadcast ?? "255.255.255.255"
            // Keep-alives first, so listeners know our IP before they see a status.
            if ticks % 50 == 1 {
                let ip = iface.address.split(separator: ".").compactMap { UInt8($0) }
                let mac = NetworkInterface.mac(of: iface.name) ?? [0x02, 0x46, 0x54, 0x4E, 0, 0]
                for d in sim.decks where !offline.contains(d.number) {
                    var m = mac
                    m[5] = m[5] &+ UInt8(d.number) // a distinct MAC per player
                    sender.send(DJLink.keepAlive(name: sim.playerName, device: d.number, mac: m, ip: ip),
                                host: broadcast, port: DJLink.announcePort)
                }
                if mixerOnNetwork {
                    var m = mac
                    m[5] = m[5] &+ UInt8(DJLink.mixerDevice)
                    sender.send(DJLink.keepAlive(name: "Foton Mixer", device: DJLink.mixerDevice, mac: m, ip: ip, deviceType: 2),
                                host: broadcast, port: DJLink.announcePort)
                }
            }
            if mixerOnNetwork, ticks % 7 == 3 {
                // The mixer: which channels are audible, and the master's tempo and beat.
                let onAir = (1...4).map { n in sim.decks.contains { $0.number == n && $0.onAir } }
                sender.send(DJLink.channelsOnAir(onAir), host: broadcast, port: DJLink.beatPort)
                sender.send(DJLink.mixerStatus(bpm: masterBPM(), beatInBar: masterPhase()?.beatInBar ?? 1),
                            host: broadcast, port: DJLink.statusPort)
            }
            for packet in sim.packets(at: time) where !offline.contains(Self.device(of: packet)) {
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
        for (n, r) in remotes where r.seen < cutoff {
            remotes[n] = nil
            master.forget(n)
            applyMasterState()
        }
        let stale = peerSeen.filter { $0.value < cutoff }.map(\.key)
        guard !stale.isEmpty else { return }
        for n in stale {
            peerSeen[n] = nil
            peers[n] = nil
        }
    }

    /// Listens on 50000 for other devices (Foton, mixers, real players) to show who's on the network, and on
    /// 50001/50002 for their beats, status and commands (sync, master handoff).
    private func listenForPeers() {
        let ownNumbers = Set(sim.decks.map(\.number))
        let ownIP = currentInterface?.address
        listen(DJLink.announcePort) { [weak self] bytes, _ in
            guard case .announcement(let a)? = DJLink.parse(bytes) else { return }
            if a.ip == ownIP && (ownNumbers.contains(a.number) || a.number == DJLink.mixerDevice) { return }
            self?.peers[a.number] = "\(a.name) · \(a.ip)"
            self?.peerSeen[a.number] = self?.now
        }
        // Beats and status are broadcast: any socket on the port gets them. Commands (sync, master handoff)
        // are unicast to this Mac, and other apps here (Foton, VJ software) listen on 50001 too: a socket bound
        // to our own address wins those over their wildcard ones. 50002 stays shared, so Foton keeps the status
        // real players unicast to it.
        for port in [DJLink.beatPort, DJLink.statusPort] {
            listen(port) { [weak self] bytes, ip in self?.receive(bytes, from: ip) }
        }
        if let ownIP { listen(DJLink.beatPort, address: ownIP) { [weak self] bytes, ip in self?.receive(bytes, from: ip) } }
    }

    /// A UDP socket on `port` (shared with other apps on this Mac), delivering datagrams on the main actor.
    private func listen(_ port: UInt16, address: String? = nil, _ handle: @escaping @MainActor ([UInt8], String) -> Void) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: address.map { inet_addr($0) } ?? INADDR_ANY)
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else {
            close(fd)
            return
        }
        listeners.append(fd)
        Thread.detachNewThread { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 2048)
            while true {
                var from = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &length) }
                }
                guard n > 0 else { return } // closed
                let bytes = Array(buffer[0..<n])
                let ip = String(cString: inet_ntoa(from.sin_addr))
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.listeners.contains(fd) else { return }
                        handle(bytes, ip)
                    }
                }
            }
        }
    }
}

/// Cues edited in Foton Decks, saved per track (the USB is never written).
enum CueStore {
    static var folder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("Foton Decks/Cues", isDirectory: true)
        // Cues saved before the rename (when the app was called "Virtual CDJ") move over once.
        let old = support.appendingPathComponent("Virtual CDJ/Cues", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path), FileManager.default.fileExists(atPath: old.path) {
            try? FileManager.default.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.moveItem(at: old, to: dir)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func save(_ cues: [DJCue], id: Int) {
        try? JSONEncoder().encode(cues).write(to: folder.appendingPathComponent("\(id).json"))
    }

    static func load(id: Int) -> [DJCue]? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("\(id).json")) else { return nil }
        return try? JSONDecoder().decode([DJCue].self, from: data)
    }
}

extension DeckRig {
    static func device(of packet: DJLink.Packet) -> Int {
        switch packet {
        case .status(let s): s.device
        case .beat(let b): b.device
        case .position(let p): p.device
        case .announcement(let a): a.number
        }
    }
}
