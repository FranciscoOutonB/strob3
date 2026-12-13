import Foundation
import FotonCore
import Observation
#if canImport(LinkKit)
import LinkKit
import UIKit
#elseif canImport(CAbletonLink)
import CAbletonLink
#endif

/// Ableton Link: joins the Link session on the local network, so Foton shares tempo and beat phase
/// with Live, Resolume, R3NE and any Link app.
///
/// LICENSE. Two SDKs, both kept out of git:
/// - iPad: LinkKit (Vendor/LinkKit, scripts/linkkit.sh), under Ableton's own SDK license, which allows the App Store.
///   With LinkKit the user turns Link on and off in Ableton's settings pane, not with a toggle of ours.
/// - Mac: the open-source Link (Vendor/AbletonLink, scripts/ableton_link.sh), GPLv2+. See LEGAL.md.
@MainActor @Observable
final class AbletonLinkService {
    /// Whether this build includes a Link SDK.
    static var isAvailable: Bool {
        #if canImport(LinkKit) || canImport(CAbletonLink)
        true
        #else
        false
        #endif
    }

    /// LinkKit: Link is switched on in Ableton's settings pane (`makeSettingsController`), and `enabled` mirrors it.
    static var usesSettingsPane: Bool {
        #if canImport(LinkKit)
        true
        #else
        false
        #endif
    }

    var enabled = UserDefaults.standard.bool(forKey: "abletonLink.enabled") {
        didSet {
            if !Self.usesSettingsPane {
                UserDefaults.standard.set(enabled, forKey: "abletonLink.enabled")
                session?.setEnabled(enabled)
            }
            if !enabled { peers = 0; sessionBPM = nil }
        }
    }
    /// Other Link apps in the session.
    private(set) var peers = 0
    /// Session tempo, while Link is on.
    private(set) var sessionBPM: Double?

    @ObservationIgnored private let session: LinkSession?

    init() {
        #if canImport(LinkKit) || canImport(CAbletonLink)
        session = LinkSession(bpm: 120)
        #else
        session = nil
        #endif
        if Self.usesSettingsPane {
            enabled = session?.isEnabled ?? false
        } else {
            session?.setEnabled(enabled)
        }
    }

    /// Session tempo and beat (quantum 4: beat 0 is the one of a bar), read once per engine frame.
    /// Capturing the app session state never blocks.
    func sample() -> (bpm: Double, beat: Double)? {
        guard let session else { return nil }
        if Self.usesSettingsPane, session.isEnabled != enabled { enabled = session.isEnabled }
        guard enabled else { return nil }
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

    /// Ableton's rule for iOS: Link stops advertising while the app is in the background (STROB3 makes no
    /// audio or MIDI there) and comes back when it is active again.
    func setActive(_ active: Bool) {
        session?.setActive(active)
    }

    #if canImport(LinkKit)
    /// Ableton's Link settings pane (on/off, notifications, connected apps). Required by the LinkKit guidelines.
    func makeSettingsController() -> UIViewController? {
        session.map { ABLLinkSettingsViewController.instance($0.ref) }
    }
    #endif
}

#if canImport(LinkKit)
/// Thin wrapper over LinkKit's C API (ABLLink). Times are host times (mach_absolute_time).
private final class LinkSession {
    let ref: ABLLinkRef

    init(bpm: Double) {
        ref = ABLLinkNew(bpm)
    }

    deinit { ABLLinkDelete(ref) }

    var isEnabled: Bool { ABLLinkIsEnabled(ref) }
    func setEnabled(_ on: Bool) {}
    func setActive(_ on: Bool) { ABLLinkSetActive(ref, on) }

    func sample(quantum: Double) -> (bpm: Double, beat: Double, peers: Int) {
        let state = ABLLinkCaptureAppSessionState(ref)
        let now = mach_absolute_time()
        return (ABLLinkGetTempo(state), ABLLinkBeatAtTime(state, now, quantum), Int(ABLLinkNumPeers(ref)))
    }

    func setTempo(_ bpm: Double) {
        let state = ABLLinkCaptureAppSessionState(ref)
        ABLLinkSetTempo(state, bpm, mach_absolute_time())
        ABLLinkCommitAppSessionState(ref, state)
    }
}
#elseif canImport(CAbletonLink)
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

    var isEnabled: Bool { false }
    func setEnabled(_ on: Bool) { abl_link_enable(link, on) }
    func setActive(_ on: Bool) {}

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
    var isEnabled: Bool { false }
    func setEnabled(_ on: Bool) {}
    func setActive(_ on: Bool) {}
    func sample(quantum: Double) -> (bpm: Double, beat: Double, peers: Int) { (120, 0, 0) }
    func setTempo(_ bpm: Double) {}
}
#endif
