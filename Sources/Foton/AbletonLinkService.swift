import Foundation
import FotonCore
import Observation
#if canImport(CAbletonLink)
import CAbletonLink
#endif

/// Ableton Link: joins the Link session on the local network, so Foton shares tempo and beat phase
/// with Live, Resolume, R3NE and any Link app.
///
/// LICENSE: Link is GPLv2+. It is compiled in only when its SDK is in Vendor/AbletonLink (local builds,
/// see scripts/ableton_link.sh); shipping it in Foton needs Ableton's proprietary license. See LEGAL.md.
@MainActor @Observable
final class AbletonLinkService {
    /// Whether this build includes the Link SDK.
    static var isAvailable: Bool {
        #if canImport(CAbletonLink)
        true
        #else
        false
        #endif
    }

    var enabled = UserDefaults.standard.bool(forKey: "abletonLink.enabled") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "abletonLink.enabled")
            session?.setEnabled(enabled)
            if !enabled { peers = 0; sessionBPM = nil }
        }
    }
    /// Other Link apps in the session.
    private(set) var peers = 0
    /// Session tempo, while Link is on.
    private(set) var sessionBPM: Double?

    @ObservationIgnored private let session: LinkSession?

    init() {
        #if canImport(CAbletonLink)
        session = LinkSession(bpm: 120)
        #else
        session = nil
        #endif
        session?.setEnabled(enabled)
    }

    /// Session tempo and beat (quantum 4: beat 0 is the one of a bar), read once per engine frame.
    /// Capturing the app session state never blocks.
    func sample() -> (bpm: Double, beat: Double)? {
        guard enabled, let session else { return nil }
        let s = session.sample(quantum: 4)
        if peers != s.peers { peers = s.peers }
        if sessionBPM.map({ abs($0 - s.bpm) > 0.005 }) ?? true { sessionBPM = s.bpm }
        return (s.bpm, s.beat)
    }

    /// Proposes a new session tempo (everyone in the session follows it).
    func setTempo(_ bpm: Double) {
        guard enabled else { return }
        session?.setTempo(bpm)
    }
}

#if canImport(CAbletonLink)
/// Thin wrapper over the SDK's C API (abl_link).
private final class LinkSession {
    private let link: abl_link
    private let state: abl_link_session_state

    init(bpm: Double) {
        link = abl_link_create(bpm)
        state = abl_link_create_session_state()
    }

    deinit {
        abl_link_enable(link, false)
        abl_link_destroy_session_state(state)
        abl_link_destroy(link)
    }

    func setEnabled(_ on: Bool) { abl_link_enable(link, on) }

    func sample(quantum: Double) -> (bpm: Double, beat: Double, peers: Int) {
        abl_link_capture_app_session_state(link, state)
        let now = abl_link_clock_micros(link)
        return (abl_link_tempo(state), abl_link_beat_at_time(state, now, quantum), Int(abl_link_num_peers(link)))
    }

    func setTempo(_ bpm: Double) {
        abl_link_capture_app_session_state(link, state)
        abl_link_set_tempo(state, bpm, abl_link_clock_micros(link))
        abl_link_commit_app_session_state(link, state)
    }
}
#else
private final class LinkSession {
    func setEnabled(_ on: Bool) {}
    func sample(quantum: Double) -> (bpm: Double, beat: Double, peers: Int) { (120, 0, 0) }
    func setTempo(_ bpm: Double) {}
}
#endif
