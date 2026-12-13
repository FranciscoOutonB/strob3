import FotonCore
import SwiftUI

struct ContentView: View {
    @Environment(FotonLink.self) private var link
    @State private var showSettings = false
    /// 0 = automatic (fits the screen), otherwise a fixed scale chosen in settings.
    @AppStorage("uiScale") private var chosenScale = 0.0

    /// 1 = the layout as designed for a 13" iPad in landscape (1376×1032 pt).
    static func autoScale(for size: CGSize) -> CGFloat {
        let fit = min(size.width / 1376, size.height / 1032)
        // Portrait is narrow but tall: don't shrink as much as the width alone would say.
        let portrait = size.height > size.width ? min(size.width / 1032, size.height / 1376) : fit
        return min(max(max(fit, portrait), 0.62), 1)
    }

    var body: some View {
        GeometryReader { geo in
            let ui = chosenScale > 0 ? CGFloat(chosenScale) : Self.autoScale(for: geo.size)
            let gap = 10 * ui
            VStack(spacing: gap) {
                TopBar(showSettings: $showSettings)
                HStack(spacing: gap) {
                    ExecutorBank()
                    MasterColumn().frame(width: 200 * ui)
                }
                .frame(maxHeight: .infinity)
                HStack(spacing: gap) {
                    FXPanel().frame(width: min(360 * ui, geo.size.width * 0.45))
                    PoolPanel()
                }
                .frame(height: 270 * ui)
            }
            .padding(gap)
            .environment(\.ui, ui)
        }
        .background(Palette.background.ignoresSafeArea())
        .overlay(alignment: .top) { ConnectionBanner(showSettings: $showSettings) }
        .sheet(isPresented: $showSettings) {
            ConnectionSettings()
                .presentationDetents([.large])
                .modifier(PageSizedSheet())
        }
        .preferredColorScheme(.dark)
        .persistentSystemOverlays(.hidden)
    }
}

// MARK: - Top bar

struct TopBar: View {
    @Environment(FotonLink.self) private var link
    @Environment(ShowHost.self) private var host
    @Environment(\.ui) private var ui
    @Binding var showSettings: Bool

    var body: some View {
        let s = link.status
        HStack(spacing: 14 * ui) {
            Button { showSettings = true } label: {
                HStack(spacing: 8) {
                    Circle().fill(dotColor).frame(width: 12, height: 12)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(s.show.isEmpty ? "STROB3" : s.show).font(.headline).lineLimit(1)
                        Text(subtitle).font(.caption).foregroundStyle(link.mode == .show && host.outputError != nil ? Palette.off : Palette.dim).lineLimit(1)
                    }
                    Image(systemName: "gearshape.fill").foregroundStyle(Palette.dim)
                }
                .padding(.horizontal, 12 * ui).frame(height: 56 * ui)
                .background(RoundedRectangle(cornerRadius: 12).fill(Palette.panel))
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 320 * ui, alignment: .leading)

            if !s.timecode.isEmpty {
                Text(s.timecode).font(.system(size: 20 * ui, weight: .semibold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.6).foregroundStyle(Palette.dim)
            }
            Spacer(minLength: 0)

            if link.mode == .show, host.audioSource != .off {
                AudioMeter(bands: host.bands, hits: host.hits).frame(width: 120 * ui, height: 52 * ui)
            }

            if link.gamepad.connected != nil {
                GamepadBadge(executor: link.gamepad.executor, names: s.executors.map(\.name),
                             shift: link.gamepad.shiftActive, fine: link.gamepad.fineActive)
            }

            HStack(spacing: 8) {
                Text("PROG \(s.programmer)").font(.caption.bold().monospacedDigit())
                    .foregroundStyle(s.programmer > 0 ? Palette.flash : Palette.dim)
                PadButton(lit: false, tint: Palette.off, onPress: { link.send(.clear) }) { Text("CLEAR") }
                    .frame(width: 84 * ui, height: 56 * ui)
            }

            HStack(spacing: 6) {
                PadButton(lit: false, tint: Palette.dim, onPress: { link.send(.setBPM(max(s.bpm.rounded() - 1, 20))) }) {
                    Image(systemName: "minus")
                }
                .frame(width: 44 * ui, height: 56 * ui)
                VStack(spacing: 0) {
                    Text(String(format: "%.1f", s.bpm))
                        .font(.system(size: 30 * ui, weight: .heavy, design: .rounded).monospacedDigit())
                    Text("BPM").font(.caption2.bold()).foregroundStyle(Palette.dim)
                }
                .frame(width: 96 * ui)
                PadButton(lit: false, tint: Palette.dim, onPress: { link.send(.setBPM(min(s.bpm.rounded() + 1, 300))) }) {
                    Image(systemName: "plus")
                }
                .frame(width: 44 * ui, height: 56 * ui)
                PadButton(lit: false, tint: Palette.flash, onPress: { link.send(.tap) }) { Text("TAP") }
                    .frame(width: 96 * ui, height: 56 * ui)
            }
        }
        .frame(height: 56 * ui)
    }

    private var subtitle: String {
        if link.mode == .show {
            if let error = host.outputError { return error }
            return host.output.enabled ? "En esta iPad · \(host.output.proto.rawValue) \(host.output.host)" : "En esta iPad · DMX apagado"
        }
        return link.peer.isEmpty ? "Sin conexión" : link.peer
    }

    private var dotColor: Color {
        if link.mode == .show { return host.outputError == nil ? Palette.go : Palette.off }
        switch link.phase {
        case .connected: return Palette.go
        case .connecting: return Palette.flash
        case .lost: return Palette.off
        case .searching: return Palette.dim
        }
    }
}

struct ConnectionBanner: View {
    @Environment(FotonLink.self) private var link
    @Binding var showSettings: Bool

    var body: some View {
        if link.phase != .connected {
            Button { showSettings = true } label: {
                HStack(spacing: 10) {
                    ProgressView().tint(.black)
                    Text(message).font(.headline)
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(Capsule().fill(link.phase == .lost ? Palette.off : Palette.flash))
            }
            .buttonStyle(.plain)
            .padding(.top, 90)
            .transition(.opacity)
        }
    }

    private var message: String {
        switch link.phase {
        case .searching: link.useManual ? "Escribe la dirección de STROB3" : "Buscando STROB3 en la red…"
        case .connecting: "Conectando con \(link.peer)…"
        case .lost: "Se perdió STROB3 — reintentando…"
        case .connected: ""
        }
    }
}

// MARK: - Executors

struct ExecutorBank: View {
    @Environment(FotonLink.self) private var link
    @Environment(\.ui) private var ui
    /// 0 = executors, 1 = fixture faders, 2 = plan + full control of the selection, 3 = color of the selection.
    @AppStorage("bank") private var bank = 0
    @State private var execPage = 0
    @State private var fixturePage = 0

    var body: some View {
        GeometryReader { geo in
            let s = link.status
            let fixtures = bank == 1
            let plan = bank == 2
            let colorTab = bank == 3
            let editTab = bank >= 4
            let count = plan || colorTab || editTab ? 0 : fixtures ? s.fixtures.count : s.executors.count
            let perPage = max(3, Int(geo.size.width / ((fixtures ? 84 : 128) * ui)))
            let pages = max(1, (count + perPage - 1) / perPage)
            let current = min(fixtures ? fixturePage : execPage, pages - 1)
            let range = (current * perPage)..<min(count, (current + 1) * perPage)

            VStack(spacing: 8 * ui) {
                HStack(spacing: 8 * ui) {
                    TabChip(title: "Executors", lit: bank == 0) { bank = 0 }
                    TabChip(title: "Luminarias", lit: fixtures) { bank = 1 }
                    TabChip(title: "Planta", lit: plan) { bank = 2 }
                    TabChip(title: "Color", lit: colorTab) { bank = 3 }
                    if link.mode == .show {
                        TabChip(title: "Phasers", lit: bank == 4) { bank = 4 }
                        TabChip(title: "Patrones", lit: bank == 5) { bank = 5 }
                        TabChip(title: "Patch", lit: bank == 6) { bank = 6 }
                    }
                    Divider().frame(height: 30 * ui).padding(.horizontal, 4 * ui)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8 * ui) {
                            if pages > 1 {
                                ForEach(0..<pages, id: \.self) { p in
                                    TabChip(title: pageTitle(p, perPage: perPage, count: count, fixtures: fixtures),
                                            lit: p == current, tint: Palette.dim) {
                                        if fixtures { fixturePage = p } else { execPage = p }
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(height: 44 * ui)
                .clipped()

                if plan {
                    PlanControl()
                } else if colorTab {
                    ColorTab()
                } else if bank == 4 {
                    PhasersTab()
                } else if bank == 5 {
                    PatternsTab()
                } else if bank == 6 {
                    PatchTab()
                } else {
                HStack(spacing: 8 * ui) {
                    if count == 0 {
                        Text(link.phase != .connected ? "Sin datos de STROB3"
                             : fixtures ? "No hay luminarias con número" : "El show no tiene executors")
                            .foregroundStyle(Palette.dim)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ForEach(Array(range), id: \.self) { i in
                            if fixtures {
                                FixtureStrip(fixture: s.fixtures[i])
                            } else {
                                ExecutorStrip(number: i + 1, exec: s.executors[i], selected: s.selectedList == i + 1)
                            }
                        }
                        ForEach(0..<(perPage - range.count), id: \.self) { _ in Color.clear }
                    }
                }
                }
            }
        }
        .padding(8 * ui)
        .background(RoundedRectangle(cornerRadius: 16).fill(Palette.panel))
    }

    /// Executors by position (1–8); fixtures by their own numbers (101–108).
    private func pageTitle(_ p: Int, perPage: Int, count: Int, fixtures: Bool) -> String {
        let first = p * perPage, last = min(count, (p + 1) * perPage) - 1
        guard fixtures else { return "\(first + 1)–\(last + 1)" }
        let list = link.status.fixtures
        guard list.indices.contains(first), list.indices.contains(last) else { return "\(p + 1)" }
        return "\(list[first].number)–\(list[last].number)"
    }
}

/// A fixture fader: intensity in Foton's programmer. It shows the live output, so it moves with cues and effects.
struct FixtureStrip: View {
    @Environment(FotonLink.self) private var link
    @Environment(\.ui) private var ui
    let fixture: RemoteStatus.Fixture

    var body: some View {
        VStack(spacing: 6 * ui) {
            VStack(spacing: 1) {
                Text("\(fixture.number)")
                    .font(.system(size: 15 * ui, weight: .heavy, design: .rounded).monospacedDigit())
                Text(fixture.name)
                    .font(.system(size: 11 * ui, weight: .semibold)).foregroundStyle(Palette.dim)
                    .lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 44 * ui)
            .background(RoundedRectangle(cornerRadius: 8).fill(fixture.programmed ? Palette.flash.opacity(0.25) : Color.clear))

            Fader(value: fixture.level, tint: fixture.programmed ? Palette.flash : Palette.dim,
                  onChange: { link.setFixtureLevel(number: fixture.number, $0) },
                  onRelease: { link.releaseFixture(number: fixture.number) })

            PadButton(lit: false, tint: Palette.flash, onPress: {
                link.setFixtureLevel(number: fixture.number, 1)
                link.releaseFixture(number: fixture.number)
            }) { Text("FULL") }
            .frame(height: 48 * ui)
            PadButton(lit: false, tint: Palette.off, onPress: {
                link.setFixtureLevel(number: fixture.number, 0)
                link.releaseFixture(number: fixture.number)
            }) { Text("0") }
            .frame(height: 48 * ui)
        }
        .frame(maxWidth: .infinity)
    }
}

struct ExecutorStrip: View {
    @Environment(FotonLink.self) private var link
    let number: Int
    let exec: RemoteStatus.Executor
    let selected: Bool
    @Environment(\.ui) private var ui

    var body: some View {
        VStack(spacing: 6 * ui) {
            VStack(spacing: 1) {
                Text("\(number)  \(exec.name)")
                    .font(.system(size: 14 * ui, weight: .bold, design: .rounded)).lineLimit(1)
                Text(exec.active ? "\(exec.cueNumber) \(exec.cueName)" : "—")
                    .font(.system(size: 12 * ui).monospacedDigit()).foregroundStyle(exec.active ? Palette.go : Palette.dim).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5 * ui)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Palette.line : Color.clear))

            Fader(value: exec.level, tint: exec.active ? Palette.go : Palette.dim,
                  onChange: { link.setLevel(exec: number, $0) },
                  onRelease: { link.release("/foton/state/exec/\(number)/level") })

            PadButton(lit: exec.active, tint: Palette.go, onPress: { link.send(.go(list: number)) }) { Text("GO") }
                .frame(height: 56 * ui)
            HStack(spacing: 6 * ui) {
                PadButton(lit: false, tint: Palette.dim, onPress: { link.send(.back(list: number)) }) {
                    Image(systemName: "backward.fill")
                }
                PadButton(lit: false, tint: Palette.off, onPress: { link.send(.off(list: number)) }) { Text("OFF") }
            }
            .frame(height: 48 * ui)
            PadButton(lit: exec.flash, tint: Palette.flash,
                      onPress: { link.send(.flash(list: number, true)) },
                      onRelease: { link.send(.flash(list: number, false)) }) { Text("FLASH") }
                .frame(height: 56 * ui)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Masters

struct MasterColumn: View {
    @Environment(FotonLink.self) private var link
    @Environment(\.ui) private var ui

    var body: some View {
        let s = link.status
        VStack(spacing: 8 * ui) {
            HStack(spacing: 8 * ui) {
                VStack(spacing: 6 * ui) {
                    Text("MASTER").font(.caption.bold()).foregroundStyle(Palette.dim)
                    Fader(value: s.master, tint: Palette.master,
                          onChange: { link.setMaster($0) },
                          onRelease: { link.release("/foton/state/master") })
                }
                VStack(spacing: 6 * ui) {
                    Text("VELOC.").font(.caption.bold()).foregroundStyle(Palette.dim)
                    Fader(value: s.speed, range: 0...2, tint: Palette.speed,
                          label: { "\(Int(($0 * 100).rounded()))%" },
                          onChange: { link.setSpeed($0) },
                          onRelease: { link.release("/foton/state/speed") })
                }
            }
            PadButton(lit: false, tint: Palette.speed, onPress: { link.setSpeed(1); link.release("/foton/state/speed") }) {
                Text("VELOC. 1×")
            }
            .frame(height: 44 * ui)
            PadButton(lit: s.blackout, tint: Palette.off, onPress: { link.send(.blackout(!s.blackout)) }) {
                Text("BLACKOUT")
            }
            .frame(height: 64 * ui)
        }
        .padding(8 * ui)
        .background(RoundedRectangle(cornerRadius: 16).fill(Palette.panel))
    }
}

// MARK: - Live FX

struct FXPanel: View {
    @Environment(FotonLink.self) private var link
    @AppStorage("strobeDivision") private var strobeDivision = BeatDivision.sixteenth.rawValue
    @AppStorage("chaseDivision") private var chaseDivision = BeatDivision.eighth.rawValue
    @Environment(\.ui) private var ui

    var body: some View {
        let s = link.status
        VStack(spacing: 8 * ui) {
            HStack {
                Text("FX EN VIVO").font(.caption.bold()).foregroundStyle(Palette.dim)
                Spacer()
                Text("toque = fijo · mantener = momentáneo").font(.caption2).foregroundStyle(Palette.dim)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            HStack(spacing: 8 * ui) {
                LatchButton(lit: s.strobe != 0, tint: .white, set: { on in
                    link.send(.strobe(on ? BeatDivision(rawValue: strobeDivision) : nil))
                }) { Text("STROBE") }
                LatchButton(lit: s.blinder, tint: Palette.blinder, set: { link.send(.blinder($0)) }) { Text("BLINDER") }
                LatchButton(lit: s.chase != 0, tint: Palette.chase, set: { on in
                    link.send(.chase(on ? BeatDivision(rawValue: chaseDivision) : nil))
                }) { Text("CHASE") }
            }
            .frame(maxHeight: .infinity)
            DivisionPicker(title: "Strobe", selection: $strobeDivision, tint: .white)
            DivisionPicker(title: "Chase", selection: $chaseDivision, tint: Palette.chase)
            PadButton(lit: false, tint: Palette.off, onPress: { link.send(.fxOff) }) { Text("FX OFF") }
                .frame(height: 48 * ui)
        }
        .padding(10 * ui)
        .background(RoundedRectangle(cornerRadius: 16).fill(Palette.panel))
    }
}

struct DivisionPicker: View {
    let title: String
    @Binding var selection: Int
    let tint: Color
    @Environment(\.ui) private var ui

    var body: some View {
        HStack(spacing: 6 * ui) {
            Text(title).font(.caption.bold()).foregroundStyle(Palette.dim).frame(width: 52 * ui, alignment: .leading)
                .lineLimit(1).minimumScaleFactor(0.7)
            ForEach([BeatDivision.quarter, .eighth, .sixteenth, .thirtySecond], id: \.self) { d in
                Button {
                    Haptics.soft()
                    selection = d.rawValue
                } label: {
                    Text("1/\(d.rawValue)")
                        .font(.system(size: 14 * ui, weight: .bold, design: .rounded))
                        .foregroundStyle(selection == d.rawValue ? Color.black : Palette.text)
                        .frame(maxWidth: .infinity, minHeight: 34 * ui)
                        .background(RoundedRectangle(cornerRadius: 8).fill(selection == d.rawValue ? tint : Palette.well))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Groups and presets

struct PoolPanel: View {
    @Environment(FotonLink.self) private var link
    /// 0 = groups, 1…6 = preset feature.
    @AppStorage("pool") private var pool = 0
    @Environment(\.ui) private var ui

    static let features = ["Dimmer", "Posición", "Gobo", "Color", "Haz", "Control"]

    var body: some View {
        let s = link.status
        VStack(spacing: 8 * ui) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6 * ui) {
                    tab("Grupos", 0, count: s.groups.count)
                    ForEach(Array(Self.features.enumerated()), id: \.offset) { i, name in
                        tab(name, i + 1, count: s.presets[i].count)
                    }
                }
            }
            let items = pool == 0 ? s.groups : s.presets[pool - 1]
            if items.isEmpty {
                Text(pool == 0 ? "El show no tiene grupos" : "No hay presets de \(Self.features[pool - 1])")
                    .foregroundStyle(Palette.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120 * ui), spacing: 8 * ui)], spacing: 8 * ui) {
                        ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                            TileButton(title: item.name.isEmpty ? "\(i + 1)" : item.name,
                                       subtitle: pool == 0 ? "G\(i + 1)" : "\(pool).\(i + 1)",
                                       lit: item.active, tint: pool == 0 ? Palette.speed : Palette.preset) {
                                link.send(pool == 0 ? .group(i + 1) : .preset(feature: pool, number: i + 1))
                            }
                        }
                    }
                }
            }
        }
        .padding(10 * ui)
        .background(RoundedRectangle(cornerRadius: 16).fill(Palette.panel))
    }

    private func tab(_ title: String, _ value: Int, count: Int) -> some View {
        TabChip(title: count > 0 ? "\(title) \(count)" : title, lit: pool == value, faded: count == 0) { pool = value }
    }
}

/// Settings as a full page sheet: the show section is long and must scroll on any iPad.
struct PageSizedSheet: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}

/// Gamepad connected: which executor its buttons drive, and the shift / fine layers.
struct GamepadBadge: View {
    var executor: Int
    var names: [String]
    var shift: Bool
    var fine: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "gamecontroller.fill")
            VStack(alignment: .leading, spacing: 0) {
                Text("EJEC \(executor)").font(.caption.bold().monospacedDigit())
                if names.indices.contains(executor - 1) {
                    Text(names[executor - 1]).font(.caption2).lineLimit(1)
                }
            }
            if shift { Text("⧉").font(.caption.bold()).foregroundStyle(Palette.flash) }
            if fine { Text("FINO").font(.caption2.bold()).foregroundStyle(.orange) }
        }
        .foregroundStyle(.green)
        .padding(.horizontal, 10).frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.panel))
        .help(GamepadMapper.help)
    }
}
