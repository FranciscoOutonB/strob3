import Foundation
import FotonCore

// MARK: - FotonP1M
// The iCON P1-M as Foton's desk (protocol: P1MSurface, shared with R3NE).
// Foton owns the desk's SECOND DAW slot, in its Live mode: while the desk is
// on another slot nothing here sends or acts.
//   Strips 1-8   the executors (cue lists), eight at a time: fader = level,
//                the strip shows the list over its current cue, ring = fade.
//                REC  GO · SOLO  flash (held) · MUTE  off · SELECT  select.
//   Master fader the grand master.
//   BANK ◀ ▶     the previous / next eight executors. One more ▶ after the
//                last executors are the SELECTION pages: the faders are
//                every function of the selected fixtures (programmer):
//                dimmer, pan, tilt, colours, zoom/focus/iris, then shutter,
//                gobos, wheels, control… eight per page; BANK ▶ goes on to
//                the next eight, CHANNEL ◀ ▶ moves one at a time.
//   Transport    PLAY and ▶▶ GO, ◀◀ BACK, STOP off — on the selected list.
//                REC clears the programmer.
//   F1 blackout · F2 blinder (held) · F3 TAP · F4 FX off · F5 highlight.
//   Touchscreen  rows 1-2 the first eight groups (select; the name is the
//                group's); row 3 STROBE 1/4 1/8 1/16 1/32; row 4 CHASE 1/4
//                1/8 1/16 and FX OFF. Lit while on; press again to stop.

@MainActor
final class FotonP1M {
    static let shared = FotonP1M()

    private weak var controller: ShowController?
    private let surface = P1MSurface(slot: 1, mode: P1MTouch.Mode.live)
    private var timer: Timer?
    private var offset = 0
    private var pending: [Int: Float] = [:]
    /// The page after the last executors: the faders edit the selected fixtures.
    private var selectionPage = false
    private var kindOffset = 0

    private static let kinds: [ChannelKind] = [.intensity, .red, .green, .blue, .white, .amber, .uv, .lime,
                                               .warmWhite, .coolWhite, .cyan, .magenta, .yellow, .zoom, .focus, .iris]
    private static let kindColor: [ChannelKind: P1M.Color] = [
        .red: .init(r: 255, g: 0, b: 0), .green: .init(r: 0, g: 255, b: 0), .blue: .init(r: 0, g: 60, b: 255),
        .amber: .init(r: 255, g: 120, b: 0), .uv: .init(r: 120, g: 0, b: 255), .lime: .init(r: 160, g: 255, b: 0),
        .cyan: .init(r: 0, g: 255, b: 255), .magenta: .init(r: 255, g: 0, b: 255), .yellow: .init(r: 255, g: 255, b: 0),
        .warmWhite: .init(r: 255, g: 180, b: 90),
    ]

    /// One fader of the selection pages.
    private enum Param: Equatable {
        case kind(ChannelKind), pan, tilt, raw(String)
    }

    /// Every function the selected fixtures have, in fader order.
    private func params(_ c: ShowController) -> [Param] {
        let fixtures = c.selectedFixtures
        guard !fixtures.isEmpty else { return [] }
        func has(_ k: ChannelKind) -> Bool { fixtures.contains { $0.mode.has(k) } }
        var out: [Param] = []
        if has(.intensity) { out.append(.kind(.intensity)) }
        if has(.pan) { out.append(.pan) }
        if has(.tilt) { out.append(.tilt) }
        out += Self.kinds.dropFirst().filter(has).map { .kind($0) }
        var seen = Set<String>()
        for f in fixtures {
            for ch in f.mode.channels where !ch.kind.isContinuous && ch.fineLevel == 0 && seen.insert(ch.name).inserted {
                out.append(.raw(ch.name))
            }
        }
        return out
    }

    /// Fader position 0…1, strip name and value text of `param` on the first selected fixture that has it.
    private func read(_ param: Param, _ shown: [Fixture]) -> (value: Double, name: String, text: String) {
        switch param {
        case .kind(let kind):
            let v = shown.first { $0.mode.has(kind) }?.state[kind] ?? 0
            return (v, kind == .intensity ? "Dimmer" : kind.label, "\(Int((v * 100).rounded()))%")
        case .pan, .tilt:
            let pan = param == .pan
            guard let f = shown.first(where: { $0.mode.has(pan ? .pan : .tilt) }) else { return (0.5, pan ? "Pan" : "Tilt", "") }
            let range = max(pan ? f.profile.panRange : f.profile.tiltRange, 1)
            let degrees = pan ? f.state.pan : f.state.tilt
            return (min(max(degrees / range + 0.5, 0), 1), pan ? "Pan" : "Tilt", "\(Int(degrees.rounded()))°")
        case .raw(let name):
            for f in shown {
                if let ch = f.mode.channels.first(where: { $0.name == name && $0.fineLevel == 0 }) {
                    let dmx = f.state.raw[name] ?? ch.defaultValue
                    let step = ch.ranges.first { ($0.start...$0.end).contains(dmx) }?.label
                    return (Double(dmx) / 255, name, step.map { String($0.prefix(P1M.cellWidth)) } ?? "\(dmx)")
                }
            }
            return (0, name, "")
        }
    }

    private func write(_ param: Param, _ v: Double, _ c: ShowController) {
        c.program { p, f in
            switch param {
            case .kind(let kind): if f.mode.has(kind) { p.values[kind] = v }
            case .pan: if f.mode.has(.pan) { p.pan = (v - 0.5) * f.profile.panRange }
            case .tilt: if f.mode.has(.tilt) { p.tilt = (v - 0.5) * f.profile.tiltRange }
            case .raw(let name):
                if f.mode.channels.contains(where: { $0.name == name }) { p.raw[name] = Int((v * 255).rounded()) }
            }
        }
    }

    /// The touchscreen's 4×4 page, left to right and top to bottom.
    private static let pad: [UInt8] = [0x2A, 0x2B, 0x2C, 0x2D, 0x50, 0x51, 0x28, 0x29,
                                       0x4C, 0x4F, 0x34, 0x35, 0x4E, 0x33, 0x54, 0x55]
    private static let strobes: [BeatDivision] = [.quarter, .eighth, .sixteenth, .thirtySecond]
    private static let chases: [BeatDivision] = [.quarter, .eighth, .sixteenth]

    func start(_ controller: ShowController) {
        guard timer == nil else { return }
        self.controller = controller
        surface.onEvent = { [weak self] e in MainActor.assumeIsolated { self?.handle(e) } }
        surface.start()
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func lists(_ c: ShowController) -> [CueList] { c.show.cueLists }

    private func list(_ strip: Int, _ c: ShowController) -> CueList? {
        let all = lists(c)
        return all.indices.contains(offset + strip) ? all[offset + strip] : nil
    }

    private let logFile = ProcessInfo.processInfo.environment["FOTON_P1M_LOG"].flatMap { FileHandle(forWritingAtPath: $0) }
    private func dlog(_ s: String) {
        logFile?.seekToEndOfFile()
        logFile?.write(String(format: "%.3f %@\n", ProcessInfo.processInfo.systemUptime, s).data(using: .utf8)!)
    }

    // MARK: In

    private func handle(_ event: P1M.Event) {
        guard let c = controller else { return }
        switch event {
        case .fader(let i, let v):
            // A burst of moves becomes one level change, on this same turn of
            // the main thread (each change redraws the UI).
            if pending.isEmpty { DispatchQueue.main.async { [weak self] in self?.applyPending() } }
            pending[i] = v
            dlog("fader \(i) -> \(v)")
        case .button(let note, let down):
            button(note, down, c)
        case .touch(let i, let down):
            dlog("touch \(i) \(down) level \(list(i, c).map { c.level(of: $0.id) } ?? -1)")
        case .encoder, .jog, .pad:
            break
        }
    }

    private func button(_ note: UInt8, _ down: Bool, _ c: ShowController) {
        // Held buttons: both edges matter.
        if (8..<16).contains(note) {
            if !selectionPage, let l = list(Int(note) - 8, c) { c.setFlash(l.id, down) }
            return
        }
        if note == P1M.Button.function(1) { c.liveFX.blinder = down; return }
        guard down else { return }
        if let k = Self.pad.firstIndex(of: note) { pad(k, c); return }
        if selectionPage {
            switch note {
            case 0..<32: return                       // the strip buttons belong to the executors
            case P1M.Button.bankLeft:
                if kindOffset > 0 { kindOffset = max(0, kindOffset - P1M.strips) } else { selectionPage = false }
                return
            case P1M.Button.bankRight:
                if kindOffset + P1M.strips < params(c).count { kindOffset += P1M.strips }
                return
            case P1M.Button.channelLeft: kindOffset = max(0, kindOffset - 1); return
            case P1M.Button.channelRight: if kindOffset + P1M.strips < params(c).count { kindOffset += 1 }; return
            default: break
            }
        }
        switch note {
        case 0..<8: if let l = list(Int(note), c) { c.go(list: l.id) }
        case 16..<24: if let l = list(Int(note) - 16, c) { c.off(list: l.id) }
        case 24..<32: if let l = list(Int(note) - 24, c) { c.selectedListID = l.id }
        case P1M.Button.bankLeft: offset = max(0, offset - P1M.strips)
        case P1M.Button.bankRight:
            if offset + P1M.strips < lists(c).count { offset += P1M.strips } else { selectionPage = true; kindOffset = 0 }
        case P1M.Button.play, P1M.Button.forward: c.go()
        case P1M.Button.rewind: c.back()
        case P1M.Button.stop: c.off()
        case P1M.Button.record: c.perform(.clear)
        case P1M.Button.function(0): c.blackout.toggle()
        case P1M.Button.function(2): c.tap()
        case P1M.Button.function(3): c.fxOff()
        case P1M.Button.function(4): c.highlight.toggle()
        default: break
        }
    }

    private func pad(_ k: Int, _ c: ShowController) {
        switch k {
        case 0..<8:
            let groups = c.show.groups
            if groups.indices.contains(k) { c.selectGroup(groups[k].id, additive: false) }
        case 8..<12:
            let d = Self.strobes[k - 8]
            c.setStrobe(c.liveFX.strobe == d ? nil : d)
        case 12..<15:
            let d = Self.chases[k - 12]
            c.setChase(c.liveFX.chase == d ? nil : d)
        default:
            c.fxOff()
        }
    }

    private func applyPending() {
        guard let c = controller else { return }
        let kinds = selectionPage ? params(c) : []
        for (i, v) in pending {
            if i == P1M.masterFader {
                c.grandMaster = Double(v)
            } else if selectionPage {
                guard kinds.indices.contains(kindOffset + i) else { continue }
                write(kinds[kindOffset + i], Double(v), c)
            } else if let l = list(i, c) {
                c.setLevel(of: l.id, Double(v))
            }
        }
        pending.removeAll()
    }

    // MARK: Out

    private func tick() {
        guard let c = controller, surface.isConnected, surface.isActive else { return }
        let all = lists(c)
        offset = min(offset, max(0, (all.count - 1) / P1M.strips * P1M.strips))
        let selected = c.selectedList?.id
        let kinds = selectionPage ? params(c) : []
        kindOffset = min(kindOffset, max(0, kinds.count - 1))
        let shown = selectionPage ? c.selectionOrder.prefix(24).compactMap { c.programmedFixture($0) } : []
        for i in 0..<P1M.strips {
            if selectionPage {
                if kinds.indices.contains(kindOffset + i) {
                    let param = kinds[kindOffset + i]
                    let (value, name, text) = read(param, shown)
                    var color = P1M.Color.white
                    if case .kind(let kind) = param { color = Self.kindColor[kind] ?? .white }
                    if case .raw = param { color = .init(r: 0, g: 160, b: 255) }
                    surface.setText(strip: i, row: 0, name)
                    surface.setText(strip: i, row: 1, text)
                    surface.setColor(strip: i, color)
                    surface.setFader(i, Float(value))
                    surface.setRing(strip: i, .bar, Float(value))
                } else {
                    surface.setText(strip: i, row: 0, i == 0 && kinds.isEmpty ? "Sin" : "")
                    surface.setText(strip: i, row: 1, i == 0 && kinds.isEmpty ? "selecc." : "")
                    surface.setColor(strip: i, .off)
                    surface.setFader(i, 0)
                    surface.setRing(strip: i, .bar, nil)
                }
                surface.setLight(P1M.Button.rec(i), on: false)
                surface.setLight(P1M.Button.solo(i), on: false)
                surface.setLight(P1M.Button.select(i), on: false)
            } else if let l = list(i, c) {
                let cue = c.cueIndex(of: l.id).flatMap { l.cues.indices.contains($0) ? l.cues[$0] : nil }
                surface.setText(strip: i, row: 0, l.name)
                surface.setText(strip: i, row: 1, cue.map { $0.name.isEmpty ? "Cue \($0.numberText)" : $0.name } ?? "-")
                surface.setColor(strip: i, cue != nil ? .init(r: 90, g: 255, b: 120) : l.id == selected ? .white : .init(r: 0, g: 60, b: 120))
                surface.setFader(i, Float(c.level(of: l.id)))
                surface.setRing(strip: i, .bar, cue != nil ? Float(c.progress(of: l.id)) : nil)
                surface.setLight(P1M.Button.rec(i), on: cue != nil)
                surface.setLight(P1M.Button.solo(i), on: c.flashing.contains(l.id))
                surface.setLight(P1M.Button.select(i), on: l.id == selected)
            } else {
                surface.setText(strip: i, row: 0, "")
                surface.setText(strip: i, row: 1, "")
                surface.setColor(strip: i, .off)
                surface.setFader(i, 0)
                surface.setRing(strip: i, .bar, nil)
                surface.setLight(P1M.Button.rec(i), on: false)
                surface.setLight(P1M.Button.solo(i), on: false)
                surface.setLight(P1M.Button.select(i), on: false)
            }
            surface.setLight(P1M.Button.mute(i), on: false)
        }
        surface.setFader(P1M.masterFader, Float(c.grandMaster))

        let groups = Array(c.show.groups.prefix(8))
        let fx = c.liveFX
        var page: [P1MTouch.Button?] = []
        for (k, note) in Self.pad.enumerated() {
            var lit = false
            switch k {
            case 0..<8:
                if k < groups.count {
                    page.append(P1MTouch.Button(note: note, label: groups[k].name))
                    lit = !c.selection.isEmpty && Set(groups[k].fixtureIDs) == c.selection
                } else {
                    page.append(nil)
                }
            case 8..<12:
                var b = P1MTouch.Button(note: note, label: "")
                b.line1 = "STROBE"; b.line2 = "1/\(Self.strobes[k - 8].rawValue)"
                page.append(b)
                lit = fx.strobe == Self.strobes[k - 8]
            case 12..<15:
                var b = P1MTouch.Button(note: note, label: "")
                b.line1 = "CHASE"; b.line2 = "1/\(Self.chases[k - 12].rawValue)"
                page.append(b)
                lit = fx.chase == Self.chases[k - 12]
            default:
                var b = P1MTouch.Button(note: note, label: "")
                b.line1 = "FX"; b.line2 = "OFF"
                page.append(b)
            }
            surface.setLight(note, on: lit)
        }
        surface.setTouchPage(page)

        surface.setLight(P1M.Button.play, on: selected.flatMap { c.cueIndex(of: $0) } != nil)
        surface.setLight(P1M.Button.function(0), on: c.blackout)
        surface.setLight(P1M.Button.function(1), on: fx.blinder)
        surface.setLight(P1M.Button.function(2), on: c.beatPhase < 0.25)
        surface.setLight(P1M.Button.function(4), on: c.highlight)
        surface.setLight(P1M.Button.bankLeft, on: selectionPage || offset > 0)
        surface.setLight(P1M.Button.bankRight, on: !selectionPage || kindOffset + P1M.strips < kinds.count)
        surface.setLight(P1M.Button.channelLeft, on: selectionPage && kindOffset > 0)
        surface.setLight(P1M.Button.channelRight, on: selectionPage && kindOffset + P1M.strips < kinds.count)
        surface.setTime(String(format: "%7.1f   ", c.liveBPM))
        surface.flush()
    }
}
