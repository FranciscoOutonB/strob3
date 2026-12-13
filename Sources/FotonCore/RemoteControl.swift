import Foundation

/// Something an external controller (OSC, MIDI, Companion) can ask Foton to do.
public enum RemoteAction: Equatable, Sendable {
    case go(list: Int?)
    case back(list: Int?)
    case off(list: Int?)
    case gotoCue(Double, list: Int?)
    case clear
    case tap
    case setBPM(Double)
    /// nil toggles.
    case blackout(Bool?)
    case highlight(Bool?)
    case master(Double)
    case level(list: Int, Double)
    case preset(feature: Int, number: Int)
    case group(Int)
    case command(String)
    /// Executor flash: full level while held (true = pressed).
    case flash(list: Int, Bool)
    /// Executor swap: only this executor's dimmer while held.
    case swap(list: Int, Bool)
    case strobe(BeatDivision?)
    /// nil toggles; momentary buttons send true/false.
    case blinder(Bool?)
    case chase(BeatDivision?)
    /// Intensity hit on every step (nil = off).
    case pulse(BeatDivision?)
    /// Random fixtures lit on every step (nil = off).
    case sparkle(BeatDivision?)
    /// Everything in the FX scope dark; nil toggles.
    case kill(Bool?)
    /// Everything in the FX scope at full in a color (nil = off).
    case colorFlash(FlashColor?)
    case fxOff
    /// Speed master of phasers and marker movements (0…2, 1 = normal).
    case speed(Double)
    /// The sender wants state feedback.
    case subscribe
    /// Keep-alive: Foton answers /foton/pong so the client knows it's still there.
    case ping
    /// Intensity of one fixture (by its user number) in the programmer, without changing the selection.
    case fixtureLevel(number: Int, Double)
    /// Selects a fixture by number: alone, or added to / removed from the selection (`add`).
    case selectFixture(number: Int, add: Bool)
    case selectNone
    /// Sets a parameter of the selection (`RemoteStatus.Param.id`) to 0…1.
    case param(String, Double)
    /// Moves the selected heads by pan/tilt degrees, keeping their spread and mirroring (XY pad drag).
    case nudge(pan: Double, tilt: Double)
    /// Puts every selected head at pan/tilt degrees from center, mirrored ones at the mirror image (pad double tap).
    case position(pan: Double, tilt: Double)
    /// Symmetric programming: the left half of the selection moves as a mirror image.
    case mirror(pan: Bool, tilt: Bool)
    /// Color of the selection (0…1 RGB). With `useWhite`, RGBW fixtures put the common part on white.
    case color(r: Double, g: Double, b: Double, useWhite: Bool)
    /// Stores the selection in the preset pool of a feature (4 = Color).
    case storePreset(feature: Int)
}

// MARK: - OSC

public enum OSCArgument: Equatable, Sendable {
    case int(Int32)
    case float(Float)
    case string(String)
    case bool(Bool)

    /// The argument as a number. NaN and infinity come back as nil and huge values are clamped, so a single
    /// malformed packet can't reach a trapping `Int(_:)` or poison the master/BPM with NaN.
    public var number: Double? {
        let v: Double? = switch self {
        case .int(let v): Double(v)
        case .float(let v): Double(v)
        case .bool(let v): v ? 1 : 0
        case .string(let s): Double(s)
        }
        guard let v, v.isFinite else { return nil }
        return min(max(v, -Self.limit), Self.limit)
    }

    /// Largest magnitude a remote number may have: a full UInt32 (colors are 0xRRGGBB), far below Int's range.
    static let limit = Double(UInt32.max)
}

public struct OSCMessage: Equatable, Sendable {
    public var address: String
    public var arguments: [OSCArgument]

    public init(_ address: String, _ arguments: [OSCArgument] = []) {
        self.address = address
        self.arguments = arguments
    }
}

/// Minimal OSC 1.0 encoder/decoder (int32, float32, string, true/false; bundles are flattened).
public enum OSC {
    public static func encode(_ m: OSCMessage) -> [UInt8] {
        var out = padded(m.address)
        var tags = ","
        var payload: [UInt8] = []
        for a in m.arguments {
            switch a {
            case .int(let v):
                tags += "i"
                payload += withUnsafeBytes(of: v.bigEndian) { Array($0) }
            case .float(let v):
                tags += "f"
                payload += withUnsafeBytes(of: v.bitPattern.bigEndian) { Array($0) }
            case .string(let s):
                tags += "s"
                payload += padded(s)
            case .bool(let v):
                tags += v ? "T" : "F"
            }
        }
        out += padded(tags)
        out += payload
        return out
    }

    public static func parse(_ data: [UInt8]) -> [OSCMessage] {
        var i = 0
        guard let head = string(data, &i) else { return [] }
        if head == "#bundle" {
            i += 8 // time tag
            var messages: [OSCMessage] = []
            while i + 4 <= data.count {
                let size = Int(UInt32(bigEndian: data[i..<i + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
                i += 4
                guard size > 0, i + size <= data.count else { break }
                messages += parse(Array(data[i..<i + size]))
                i += size
            }
            return messages
        }
        guard head.hasPrefix("/") else { return [] }
        guard i < data.count, let tags = string(data, &i), tags.hasPrefix(",") else { return [OSCMessage(head)] }
        var args: [OSCArgument] = []
        for tag in tags.dropFirst() {
            switch tag {
            case "i":
                guard i + 4 <= data.count else { return [] }
                args.append(.int(Int32(bigEndian: data[i..<i + 4].withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })))
                i += 4
            case "f":
                guard i + 4 <= data.count else { return [] }
                let bits = UInt32(bigEndian: data[i..<i + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
                args.append(.float(Float(bitPattern: bits)))
                i += 4
            case "s":
                guard let s = string(data, &i) else { return [] }
                args.append(.string(s))
            case "T": args.append(.bool(true))
            case "F": args.append(.bool(false))
            default: return [OSCMessage(head, args)] // unsupported type: keep what we have
            }
        }
        return [OSCMessage(head, args)]
    }

    private static func padded(_ s: String) -> [UInt8] {
        var bytes = Array(s.utf8) + [0]
        while bytes.count % 4 != 0 { bytes.append(0) }
        return bytes
    }

    private static func string(_ data: [UInt8], _ i: inout Int) -> String? {
        guard i < data.count, let end = data[i...].firstIndex(of: 0) else { return nil }
        let s = String(decoding: data[i..<end], as: UTF8.self)
        i = (end + 4) & ~3
        return s
    }

    /// Maps an OSC message under /foton to an action. Buttons that send 0 on release are ignored.
    public static func action(for m: OSCMessage) -> RemoteAction? {
        let parts = m.address.split(separator: "/").map(String.init)
        guard parts.first?.lowercased() == "foton", parts.count >= 2 else { return nil }
        let first = m.arguments.first?.number
        let pressed = first.map { $0 != 0 } ?? true
        func level(_ v: Double?) -> Double? { v.map { $0 > 1 ? $0 / 100 : $0 }.map { min(max($0, 0), 1) } }
        func toggle() -> Bool? { first.map { $0 != 0 } }

        switch parts[1].lowercased() {
        case "go": return pressed ? .go(list: nil) : nil
        case "back": return pressed ? .back(list: nil) : nil
        case "off": return pressed ? .off(list: nil) : nil
        case "clear": return pressed ? .clear : nil
        case "tap": return pressed ? .tap : nil
        case "subscribe": return .subscribe
        case "ping": return .ping
        case "speed": return first.map { .speed(min(max($0, 0), 2)) }
        case "bpm": return first.map { .setBPM($0) }
        case "master": return level(first).map { .master($0) }
        case "blackout": return .blackout(toggle())
        case "highlight": return .highlight(toggle())
        case "blinder": return .blinder(toggle())
        case "strobe", "chase", "pulse", "sparkle":
            // Argument: note length (4, 8, 16…); 0 or no argument turns it off.
            let division = first.flatMap { BeatDivision(denominator: Int($0)) }
            switch parts[1].lowercased() {
            case "strobe": return .strobe(division)
            case "chase": return .chase(division)
            case "pulse": return .pulse(division)
            default: return .sparkle(division)
            }
        case "kill": return .kill(toggle())
        case "fxcolor":
            // A color name (rojo/red, azul…), or nothing / 0 to turn it off.
            if case .string(let s)? = m.arguments.first { return .colorFlash(FlashColor(name: s)) }
            return .colorFlash(nil)
        case "fxoff": return pressed ? .fxOff : nil
        case "goto":
            guard let cue = first else { return nil }
            return .gotoCue(cue, list: m.arguments.dropFirst().first?.number.map { Int($0) })
        case "cmd":
            if case .string(let s)? = m.arguments.first { return .command(s) }
            return nil
        case "group":
            guard parts.count >= 3, let n = Int(parts[2]), pressed else { return nil }
            return .group(n)
        case "preset":
            guard parts.count >= 4, let f = Int(parts[2]), let n = Int(parts[3]), pressed else { return nil }
            return .preset(feature: f, number: n)
        case "fixture":
            guard parts.count >= 4, let n = Int(parts[2]) else { return nil }
            switch parts[3].lowercased() {
            case "level": return level(first).map { .fixtureLevel(number: n, $0) }
            case "select": return .selectFixture(number: n, add: (first ?? 0) != 0)
            default: return nil
            }
        case "selectnone": return pressed ? .selectNone : nil
        case "nudge", "position":
            let v = m.arguments.compactMap(\.number)
            guard v.count >= 2 else { return nil }
            return parts[1].lowercased() == "nudge" ? .nudge(pan: v[0], tilt: v[1]) : .position(pan: v[0], tilt: v[1])
        case "color":
            let v = m.arguments.compactMap(\.number)
            guard v.count >= 3 else { return nil }
            func unit(_ x: Double) -> Double { min(max(x, 0), 1) }
            return .color(r: unit(v[0]), g: unit(v[1]), b: unit(v[2]), useWhite: v.count > 3 && v[3] != 0)
        case "storepreset":
            guard let f = first, f >= 1 else { return nil }
            return .storePreset(feature: Int(f))
        case "mirror":
            let v = m.arguments.compactMap(\.number)
            guard v.count >= 2 else { return nil }
            return .mirror(pan: v[0] != 0, tilt: v[1] != 0)
        case "param":
            guard case .string(let id)? = m.arguments.first, let v = m.arguments.dropFirst().first?.number else { return nil }
            return .param(id, min(max(v, 0), 1))
        case "exec":
            guard parts.count >= 4, let n = Int(parts[2]) else { return nil }
            switch parts[3].lowercased() {
            case "go": return pressed ? .go(list: n) : nil
            case "back": return pressed ? .back(list: n) : nil
            case "off": return pressed ? .off(list: n) : nil
            case "level": return level(first).map { .level(list: n, $0) }
            case "flash": return .flash(list: n, pressed)
            case "swap": return .swap(list: n, pressed)
            default: return nil
            }
        default:
            return nil
        }
    }
}

extension RemoteAction {
    /// The OSC message that asks Foton for this action (the inverse of `OSC.action(for:)`), as the iPad
    /// remote sends it. Momentary buttons send 1 on press and 0 on release.
    public var oscMessage: OSCMessage {
        func flag(_ on: Bool?) -> [OSCArgument] { on.map { [.int($0 ? 1 : 0)] } ?? [] }
        func exec(_ n: Int?, _ verb: String) -> String { n.map { "/foton/exec/\($0)/\(verb)" } ?? "/foton/\(verb)" }
        switch self {
        case .go(let n): return OSCMessage(exec(n, "go"))
        case .back(let n): return OSCMessage(exec(n, "back"))
        case .off(let n): return OSCMessage(exec(n, "off"))
        case .gotoCue(let cue, let list):
            return OSCMessage("/foton/goto", [.float(Float(cue))] + (list.map { [.int(Int32($0))] } ?? []))
        case .clear: return OSCMessage("/foton/clear")
        case .tap: return OSCMessage("/foton/tap")
        case .setBPM(let bpm): return OSCMessage("/foton/bpm", [.float(Float(bpm))])
        case .blackout(let on): return OSCMessage("/foton/blackout", flag(on))
        case .highlight(let on): return OSCMessage("/foton/highlight", flag(on))
        case .master(let v): return OSCMessage("/foton/master", [.float(Float(v))])
        case .level(let n, let v): return OSCMessage("/foton/exec/\(n)/level", [.float(Float(v))])
        case .preset(let f, let n): return OSCMessage("/foton/preset/\(f)/\(n)", [.int(1)])
        case .group(let n): return OSCMessage("/foton/group/\(n)", [.int(1)])
        case .command(let line): return OSCMessage("/foton/cmd", [.string(line)])
        case .flash(let n, let on): return OSCMessage("/foton/exec/\(n)/flash", flag(on))
        case .swap(let n, let on): return OSCMessage("/foton/exec/\(n)/swap", flag(on))
        case .strobe(let d): return OSCMessage("/foton/strobe", [.int(Int32(d?.rawValue ?? 0))])
        case .blinder(let on): return OSCMessage("/foton/blinder", flag(on))
        case .chase(let d): return OSCMessage("/foton/chase", [.int(Int32(d?.rawValue ?? 0))])
        case .pulse(let d): return OSCMessage("/foton/pulse", [.int(Int32(d?.rawValue ?? 0))])
        case .sparkle(let d): return OSCMessage("/foton/sparkle", [.int(Int32(d?.rawValue ?? 0))])
        case .kill(let on): return OSCMessage("/foton/kill", flag(on))
        case .colorFlash(let c): return OSCMessage("/foton/fxcolor", c.map { [.string($0.rawValue)] } ?? [])
        case .fxOff: return OSCMessage("/foton/fxoff")
        case .speed(let v): return OSCMessage("/foton/speed", [.float(Float(v))])
        case .subscribe: return OSCMessage("/foton/subscribe")
        case .ping: return OSCMessage("/foton/ping")
        case .fixtureLevel(let n, let v): return OSCMessage("/foton/fixture/\(n)/level", [.float(Float(v))])
        case .selectFixture(let n, let add): return OSCMessage("/foton/fixture/\(n)/select", [.int(add ? 1 : 0)])
        case .selectNone: return OSCMessage("/foton/selectnone")
        case .param(let id, let v): return OSCMessage("/foton/param", [.string(id), .float(Float(v))])
        case .nudge(let p, let t): return OSCMessage("/foton/nudge", [.float(Float(p)), .float(Float(t))])
        case .position(let p, let t): return OSCMessage("/foton/position", [.float(Float(p)), .float(Float(t))])
        case .mirror(let p, let t): return OSCMessage("/foton/mirror", [.int(p ? 1 : 0), .int(t ? 1 : 0)])
        case .color(let r, let g, let b, let white):
            return OSCMessage("/foton/color", [.float(Float(r)), .float(Float(g)), .float(Float(b)), .int(white ? 1 : 0)])
        case .storePreset(let f): return OSCMessage("/foton/storepreset", [.int(Int32(f))])
        }
    }
}

/// What Foton reports back to OSC clients (Companion feedbacks and variables).
public struct RemoteStatus: Equatable, Sendable {
    public struct Executor: Equatable, Sendable {
        public var name: String
        public var cueNumber: String
        public var cueName: String
        public var level: Double
        public var active: Bool
        /// Flash button held.
        public var flash: Bool

        public init(name: String, cueNumber: String, cueName: String, level: Double, active: Bool, flash: Bool = false) {
            self.name = name
            self.cueNumber = cueNumber
            self.cueName = cueName
            self.level = level
            self.active = active
            self.flash = flash
        }
    }

    /// A group or preset button: its name and whether it's lit.
    public struct Item: Equatable, Sendable {
        public var name: String
        public var active: Bool

        public init(name: String, active: Bool = false) {
            self.name = name
            self.active = active
        }
    }

    /// A fixture fader: its user number, name, output intensity and whether the programmer holds it.
    public struct Fixture: Equatable, Sendable {
        public var number: Int
        public var name: String
        public var level: Double
        public var programmed: Bool
        /// Plan position in meters (x to the right, z toward the audience), rounded to the centimeter.
        public var x: Double
        public var z: Double
        public var selected: Bool
        /// Output color as 0xRRGGBB (without intensity).
        public var color: Int

        public init(number: Int, name: String, level: Double, programmed: Bool = false, x: Double = 0, z: Double = 0,
                    selected: Bool = false, color: Int = 0xFFFFFF) {
            self.number = number
            self.name = name
            self.level = level
            self.programmed = programmed
            self.x = x
            self.z = z
            self.selected = selected
            self.color = color
        }
    }

    /// One control of the selection, like the inspector's faders and step pickers.
    public struct Param: Equatable, Sendable {
        /// `k:<ChannelKind>`, `pan`, `tilt` or `raw:<channel name>`.
        public var id: String
        public var label: String
        /// Luz, Color, Haz, Posición, Canales…
        public var group: String
        /// 0…1 (raw channels: DMX / 255).
        public var value: Double
        public var display: String
        public var programmed: Bool
        /// Named DMX steps (gobos, color wheel, shutter…); empty = plain fader.
        public var steps: [Step]
        /// `ChannelKind` raw value (intensity, colorWheel, gobo…); "pan" / "tilt" for position.
        public var kind: String

        public init(id: String, label: String, group: String, value: Double, display: String, programmed: Bool = false,
                    steps: [Step] = [], kind: String = "") {
            self.id = id
            self.label = label
            self.group = group
            self.value = value
            self.display = display
            self.programmed = programmed
            self.steps = steps
            self.kind = kind
        }
    }

    public struct Step: Equatable, Sendable {
        public var dmx: Int
        public var label: String
        /// Color of a color wheel slot ("#RRGGBB"), if known.
        public var color: String?

        public init(dmx: Int, label: String, color: String? = nil) {
            self.dmx = dmx
            self.label = label
            self.color = color
        }
    }

    /// Steps travel as one string: "dmx␞label[␞#color]␟dmx␞label…".
    static func encodeSteps(_ steps: [Step]) -> String {
        steps.map { s in "\(s.dmx)\u{1E}\(s.label)" + (s.color.map { "\u{1E}" + $0 } ?? "") }.joined(separator: "\u{1F}")
    }

    static func decodeSteps(_ text: String) -> [Step] {
        text.split(separator: "\u{1F}").compactMap { item in
            let parts = item.split(separator: "\u{1E}", maxSplits: 2, omittingEmptySubsequences: false)
            guard let dmx = Int(parts[0]) else { return nil }
            return Step(dmx: dmx, label: parts.count > 1 ? String(parts[1]) : "", color: parts.count > 2 ? String(parts[2]) : nil)
        }
    }

    /// Preset pools by feature number (1 Dimmer, 2 Posición, 3 Gobo, 4 Color, 5 Haz, 6 Control).
    public static let featureCount = 6

    public var show = ""
    public var timecode = ""
    /// Port of Foton's web control on the Mac (0 = off). The iPad downloads the show from it (`/api/show`).
    public var webPort = 0
    /// Key the web control asks for (`?k=`). Only OSC clients the Mac accepts get it.
    public var webKey = ""
    public var bpm = 120.0
    public var master = 1.0
    public var blackout = false
    public var highlight = false
    public var programmer = 0
    /// Live FX: note length of the strobe / chase (0 = off) and blinder.
    public var strobe = 0
    public var chase = 0
    public var blinder = false
    /// 1-based number of the selected executor.
    public var selectedList = 1
    public var executors: [Executor] = []
    /// Speed master of phasers and markers (0…2, 1 = normal).
    public var speed = 1.0
    public var groups: [Item] = []
    /// `presets[f - 1]` is the pool of feature `f`.
    public var presets: [[Item]] = Array(repeating: [], count: RemoteStatus.featureCount)
    /// Fixtures with a user number, by number. Levels are rounded to 1% so effects don't flood the feedback.
    public var fixtures: [Fixture] = []
    /// Venue footprint for the plan: center x, center z, width, depth (meters). Zero width = no venue.
    public var venue: [Double] = [0, 0, 0, 0]
    public var selectionCount = 0
    /// Name of the first selected fixture, or "N luminarias".
    public var selectionTitle = ""
    /// Controls of the first selected fixture (they act on the whole selection).
    public var params: [Param] = []
    public var mirrorPan = false
    public var mirrorTilt = false
    /// Pan and tilt span of the widest selected head, in degrees (0 = no moving heads selected).
    public var panSpan = 0.0
    public var tiltSpan = 0.0
    /// Visible color of the first selected color-mixing fixture (r, g, b in 0…1); empty = no such fixture.
    public var selectionColor: [Double] = []
    /// Selected moving heads on the XY pad: x, y in -1…1 (y up) and whether each moves mirrored.
    public var heads: [Head] = []

    public struct Head: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var mirrored: Bool

        public init(x: Double, y: Double, mirrored: Bool = false) {
            self.x = x
            self.y = y
            self.mirrored = mirrored
        }
    }

    /// At most this many heads travel in the feedback (one UDP packet).
    public static let maxHeads = 128

    public init() {}

    /// Every value as an OSC message under /foton/state.
    public func messages() -> [OSCMessage] {
        var m: [OSCMessage] = [
            OSCMessage("/foton/state/show", [.string(show)]),
            OSCMessage("/foton/state/web", [.int(Int32(webPort))]),
            OSCMessage("/foton/state/webkey", [.string(webKey)]),
            OSCMessage("/foton/state/timecode", [.string(timecode)]),
            OSCMessage("/foton/state/bpm", [.float(Float(bpm))]),
            OSCMessage("/foton/state/master", [.float(Float(master))]),
            OSCMessage("/foton/state/blackout", [.int(blackout ? 1 : 0)]),
            OSCMessage("/foton/state/highlight", [.int(highlight ? 1 : 0)]),
            OSCMessage("/foton/state/programmer", [.int(Int32(programmer))]),
            OSCMessage("/foton/state/strobe", [.int(Int32(strobe))]),
            OSCMessage("/foton/state/chase", [.int(Int32(chase))]),
            OSCMessage("/foton/state/blinder", [.int(blinder ? 1 : 0)]),
            OSCMessage("/foton/state/list", [.int(Int32(selectedList))]),
            OSCMessage("/foton/state/execs", [.int(Int32(executors.count))]),
        ]
        for (i, e) in executors.enumerated() {
            let p = "/foton/state/exec/\(i + 1)"
            m += [
                OSCMessage(p + "/name", [.string(e.name)]),
                OSCMessage(p + "/cue", [.string(e.cueNumber)]),
                OSCMessage(p + "/cuename", [.string(e.cueName)]),
                OSCMessage(p + "/level", [.float(Float(e.level))]),
                OSCMessage(p + "/active", [.int(e.active ? 1 : 0)]),
                OSCMessage(p + "/flash", [.int(e.flash ? 1 : 0)]),
            ]
        }
        m.append(OSCMessage("/foton/state/speed", [.float(Float(speed))]))
        m.append(OSCMessage("/foton/state/groups", [.int(Int32(groups.count))]))
        for (i, g) in groups.enumerated() {
            m += [
                OSCMessage("/foton/state/group/\(i + 1)/name", [.string(g.name)]),
                OSCMessage("/foton/state/group/\(i + 1)/active", [.int(g.active ? 1 : 0)]),
            ]
        }
        for (f, pool) in presets.enumerated() {
            m.append(OSCMessage("/foton/state/presets/\(f + 1)", [.int(Int32(pool.count))]))
            for (i, p) in pool.enumerated() {
                m += [
                    OSCMessage("/foton/state/preset/\(f + 1)/\(i + 1)/name", [.string(p.name)]),
                    OSCMessage("/foton/state/preset/\(f + 1)/\(i + 1)/active", [.int(p.active ? 1 : 0)]),
                ]
            }
        }
        m.append(OSCMessage("/foton/state/fixtures", [.int(Int32(fixtures.count))]))
        for (i, f) in fixtures.enumerated() {
            let p = "/foton/state/fixture/\(i + 1)"
            m += [
                OSCMessage(p + "/number", [.int(Int32(f.number))]),
                OSCMessage(p + "/name", [.string(f.name)]),
                OSCMessage(p + "/level", [.float(Float((f.level * 100).rounded() / 100))]),
                OSCMessage(p + "/programmed", [.int(f.programmed ? 1 : 0)]),
                OSCMessage(p + "/pos", [.float(Float((f.x * 100).rounded() / 100)), .float(Float((f.z * 100).rounded() / 100))]),
                OSCMessage(p + "/selected", [.int(f.selected ? 1 : 0)]),
                OSCMessage(p + "/color", [.int(Int32(f.color & 0xFFFFFF))]),
            ]
        }
        m.append(OSCMessage("/foton/state/venue", venue.prefix(4).map { .float(Float($0)) }))
        m.append(OSCMessage("/foton/state/sel/count", [.int(Int32(selectionCount))]))
        m.append(OSCMessage("/foton/state/sel/title", [.string(selectionTitle)]))
        m.append(OSCMessage("/foton/state/mirror", [.int(mirrorPan ? 1 : 0), .int(mirrorTilt ? 1 : 0)]))
        m.append(OSCMessage("/foton/state/sel/color", selectionColor.prefix(3).map { .float(Float(($0 * 1000).rounded() / 1000)) }))
        m.append(OSCMessage("/foton/state/sel/span", [.float(Float(panSpan)), .float(Float(tiltSpan))]))
        m.append(OSCMessage("/foton/state/sel/heads", heads.prefix(Self.maxHeads).flatMap { h -> [OSCArgument] in
            [.float(Float((h.x * 1000).rounded() / 1000)), .float(Float((h.y * 1000).rounded() / 1000)), .int(h.mirrored ? 1 : 0)]
        }))
        m.append(OSCMessage("/foton/state/sel/params", [.int(Int32(params.count))]))
        for (i, q) in params.enumerated() {
            let p = "/foton/state/sel/param/\(i + 1)"
            m += [
                OSCMessage(p + "/id", [.string(q.id)]),
                OSCMessage(p + "/label", [.string(q.label)]),
                OSCMessage(p + "/group", [.string(q.group)]),
                OSCMessage(p + "/value", [.float(Float(q.value))]),
                OSCMessage(p + "/display", [.string(q.display)]),
                OSCMessage(p + "/programmed", [.int(q.programmed ? 1 : 0)]),
                OSCMessage(p + "/steps", [.string(Self.encodeSteps(q.steps))]),
                OSCMessage(p + "/kind", [.string(q.kind)]),
            ]
        }
        return m
    }

    /// Updates this status from one feedback message (client side: the iPad remote). Returns false if
    /// the message isn't /foton/state feedback. Counts trim lists; items past the count grow them, since
    /// UDP may drop the count.
    @discardableResult
    public mutating func apply(_ m: OSCMessage) -> Bool {
        let parts = m.address.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0] == "foton", parts[1] == "state" else { return false }
        let arg = m.arguments.first
        let number = arg?.number
        let text: String? = if case .string(let s)? = arg { s } else { nil }
        let flag = number.map { $0 != 0 }
        let count = number.map { max(Int($0), 0) }
        func resize<T>(_ list: inout [T], _ n: Int, _ empty: T) {
            if list.count > n { list.removeLast(list.count - n) }
            while list.count < n { list.append(empty) }
        }
        let emptyExec = Executor(name: "", cueNumber: "", cueName: "", level: 0, active: false)
        let emptyItem = Item(name: "")
        let emptyFixture = Fixture(number: 0, name: "", level: 0)
        let emptyParam = Param(id: "", label: "", group: "", value: 0, display: "")

        switch (parts.count, parts[2]) {
        case (3, "show"): show = text ?? show
        case (3, "web"): webPort = count ?? webPort
        case (3, "webkey"): webKey = text ?? webKey
        case (3, "timecode"): timecode = text ?? timecode
        case (3, "bpm"): bpm = number ?? bpm
        case (3, "master"): master = number ?? master
        case (3, "speed"): speed = number ?? speed
        case (3, "blackout"): blackout = flag ?? blackout
        case (3, "highlight"): highlight = flag ?? highlight
        case (3, "blinder"): blinder = flag ?? blinder
        case (3, "programmer"): programmer = count ?? programmer
        case (3, "strobe"): strobe = count ?? strobe
        case (3, "chase"): chase = count ?? chase
        case (3, "list"): selectedList = count ?? selectedList
        case (3, "execs"): if let count { resize(&executors, count, emptyExec) }
        case (3, "groups"): if let count { resize(&groups, count, emptyItem) }
        case (3, "fixtures"): if let count { resize(&fixtures, count, emptyFixture) }
        case (3, "mirror"):
            let v = m.arguments.compactMap(\.number)
            if v.count >= 2 { mirrorPan = v[0] != 0; mirrorTilt = v[1] != 0 }
        case (3, "venue"):
            let v = m.arguments.compactMap(\.number)
            if v.count >= 4 { venue = Array(v.prefix(4)) }
        case (4, "sel"):
            switch parts[3] {
            case "count": selectionCount = count ?? 0
            case "title": selectionTitle = text ?? ""
            case "params": if let count { resize(&params, count, emptyParam) }
            case "color":
                let v = m.arguments.compactMap(\.number)
                selectionColor = v.count >= 3 ? Array(v.prefix(3)) : []
            case "span":
                let v = m.arguments.compactMap(\.number)
                if v.count >= 2 { panSpan = v[0]; tiltSpan = v[1] }
            case "heads":
                let v = m.arguments.compactMap(\.number)
                heads = stride(from: 0, to: v.count - 2, by: 3).map { Head(x: v[$0], y: v[$0 + 1], mirrored: v[$0 + 2] != 0) }
            default: break
            }
        case (6, "sel") where parts[3] == "param":
            guard let n = Int(parts[4]), (1...512).contains(n) else { return true }
            if params.count < n { resize(&params, n, emptyParam) }
            switch parts[5] {
            case "id": params[n - 1].id = text ?? ""
            case "label": params[n - 1].label = text ?? ""
            case "group": params[n - 1].group = text ?? ""
            case "value": params[n - 1].value = number ?? 0
            case "display": params[n - 1].display = text ?? ""
            case "programmed": params[n - 1].programmed = flag ?? false
            case "steps": params[n - 1].steps = Self.decodeSteps(text ?? "")
            case "kind": params[n - 1].kind = text ?? ""
            default: break
            }
        case (4, "presets"):
            guard let f = Int(parts[3]), (1...Self.featureCount).contains(f), let count else { return true }
            resize(&presets[f - 1], count, emptyItem)
        case (5, "exec"):
            guard let n = Int(parts[3]), (1...512).contains(n) else { return true }
            if executors.count < n { resize(&executors, n, emptyExec) }
            switch parts[4] {
            case "name": executors[n - 1].name = text ?? ""
            case "cue": executors[n - 1].cueNumber = text ?? ""
            case "cuename": executors[n - 1].cueName = text ?? ""
            case "level": executors[n - 1].level = number ?? 0
            case "active": executors[n - 1].active = flag ?? false
            case "flash": executors[n - 1].flash = flag ?? false
            default: break
            }
        case (5, "fixture"):
            guard let n = Int(parts[3]), (1...4096).contains(n) else { return true }
            if fixtures.count < n { resize(&fixtures, n, emptyFixture) }
            switch parts[4] {
            case "number": fixtures[n - 1].number = count ?? 0
            case "name": fixtures[n - 1].name = text ?? ""
            case "level": fixtures[n - 1].level = number ?? 0
            case "programmed": fixtures[n - 1].programmed = flag ?? false
            case "pos":
                let v = m.arguments.compactMap(\.number)
                if v.count >= 2 { fixtures[n - 1].x = v[0]; fixtures[n - 1].z = v[1] }
            case "selected": fixtures[n - 1].selected = flag ?? false
            case "color": fixtures[n - 1].color = count ?? 0xFFFFFF
            default: break
            }
        case (5, "group"):
            guard let n = Int(parts[3]), (1...1024).contains(n) else { return true }
            if groups.count < n { resize(&groups, n, emptyItem) }
            if parts[4] == "name" { groups[n - 1].name = text ?? "" }
            if parts[4] == "active" { groups[n - 1].active = flag ?? false }
        case (6, "preset"):
            guard let f = Int(parts[3]), (1...Self.featureCount).contains(f),
                  let n = Int(parts[4]), (1...1024).contains(n) else { return true }
            if presets[f - 1].count < n { resize(&presets[f - 1], n, emptyItem) }
            if parts[5] == "name" { presets[f - 1][n - 1].name = text ?? "" }
            if parts[5] == "active" { presets[f - 1][n - 1].active = flag ?? false }
        default: break
        }
        return true
    }

    /// Only the messages whose value changed since `old` (all of them if nil).
    public func changes(since old: RemoteStatus?) -> [OSCMessage] {
        guard let old else { return messages() }
        let before = Dictionary(old.messages().map { ($0.address, $0) }, uniquingKeysWith: { a, _ in a })
        return messages().filter { before[$0.address] != $0 }
    }
}

// MARK: - MIDI

public struct MIDIEvent: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case noteOn, noteOff, controlChange }
    public var kind: Kind
    /// 1…16
    public var channel: Int
    public var number: Int
    /// 0…127
    public var value: Int

    public init(kind: Kind, channel: Int, number: Int, value: Int) {
        self.kind = kind
        self.channel = channel
        self.number = number
        self.value = value
    }

    /// From a MIDI 1.0 channel voice message. Note on with velocity 0 counts as note off.
    public init?(status: UInt8, data1: UInt8, data2: UInt8) {
        let channel = Int(status & 0x0F) + 1
        switch status & 0xF0 {
        case 0x90: self.init(kind: data2 == 0 ? .noteOff : .noteOn, channel: channel, number: Int(data1), value: Int(data2))
        case 0x80: self.init(kind: .noteOff, channel: channel, number: Int(data1), value: Int(data2))
        case 0xB0: self.init(kind: .controlChange, channel: channel, number: Int(data1), value: Int(data2))
        default: return nil
        }
    }
}

/// A note or controller on a channel.
public struct MIDITrigger: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case note, controller }
    public var kind: Kind
    public var channel: Int
    public var number: Int

    public init(_ kind: Kind, channel: Int = 1, number: Int) {
        self.kind = kind
        self.channel = channel
        self.number = number
    }

    public func matches(_ e: MIDIEvent) -> Bool {
        guard e.channel == channel, e.number == number else { return false }
        return kind == .note ? e.kind != .controlChange : e.kind == .controlChange
    }

    public var label: String {
        kind == .note ? "Nota \(number) · canal \(channel)" : "CC \(number) · canal \(channel)"
    }
}

public enum MIDITarget: Codable, Hashable, Sendable {
    case go, back, off, clear, tap, blackout, highlight, master
    case execGo(Int)
    case execLevel(Int)
    case execFlash(Int)
    case execOff(Int)
    case strobe, blinder, chase
    case execBack(Int)
    case pulse, sparkle, kill
    case colorFlash(FlashColor)
    /// Preset button: feature group number (1 dimmer … 6 control) and position in the pool.
    case preset(Int, Int)
    case group(Int)
    case speed

    public var label: String {
        switch self {
        case .go: "GO"
        case .back: "Atrás"
        case .off: "Off"
        case .clear: "Clear"
        case .tap: "Tap tempo"
        case .blackout: "Blackout"
        case .highlight: "Highlight"
        case .master: "Master"
        case .execGo(let n): "Executor \(n) GO"
        case .execLevel(let n): "Executor \(n) nivel"
        case .execFlash(let n): "Executor \(n) flash"
        case .execOff(let n): "Executor \(n) off"
        case .strobe: "Strobe (mientras se pulsa)"
        case .blinder: "Blinder (mientras se pulsa)"
        case .chase: "Chase 1/8 (mientras se pulsa)"
        case .execBack(let n): "Executor \(n) atrás"
        case .preset(let f, let n): "Preset \(f).\(n)"
        case .group(let n): "Grupo \(n)"
        case .speed: "Velocidad (master de efectos)"
        case .pulse: "Pulso 1/4 (mientras se pulsa)"
        case .sparkle: "Sparkle 1/8 (mientras se pulsa)"
        case .kill: "Blackout FX (mientras se pulsa)"
        case .colorFlash(let c): "Flash \(c.title) (mientras se pulsa)"
        }
    }

    /// Faders map the whole range; buttons fire when pressed.
    public var isContinuous: Bool {
        switch self {
        case .master, .execLevel, .speed: true
        default: false
        }
    }

    /// Held buttons: act on press and on release.
    public var isMomentary: Bool {
        switch self {
        case .execFlash, .strobe, .blinder, .chase, .pulse, .sparkle, .kill, .colorFlash: true
        default: false
        }
    }
}

public struct MIDIMapping: Codable, Hashable, Identifiable, Sendable {
    public var target: MIDITarget
    public var trigger: MIDITrigger?
    public var id: MIDITarget { target }

    public init(_ target: MIDITarget, _ trigger: MIDITrigger?) {
        self.target = target
        self.trigger = trigger
    }
}

public struct MIDIMap: Codable, Hashable, Sendable {
    public var mappings: [MIDIMapping]
    /// LED feedback sent back to the controller: note/CC value for lit and unlit buttons.
    public var feedback = true
    public var feedbackOn = 127
    public var feedbackOff = 0
    /// Channel for feedback messages (nil = the button's own channel). Some controllers pick brightness by channel.
    public var feedbackChannel: Int?
    public var name = "Estándar"

    public init(mappings: [MIDIMapping], name: String = "Estándar", feedbackOn: Int = 127, feedbackOff: Int = 0,
                feedbackChannel: Int? = nil) {
        self.mappings = mappings
        self.name = name
        self.feedbackOn = feedbackOn
        self.feedbackOff = feedbackOff
        self.feedbackChannel = feedbackChannel
    }

    private enum CodingKeys: String, CodingKey { case mappings, feedback, feedbackOn, feedbackOff, feedbackChannel, name }

    /// Maps saved before feedback existed decode with the defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mappings = try c.decode([MIDIMapping].self, forKey: .mappings)
        feedback = try c.decodeIfPresent(Bool.self, forKey: .feedback) ?? true
        feedbackOn = try c.decodeIfPresent(Int.self, forKey: .feedbackOn) ?? 127
        feedbackOff = try c.decodeIfPresent(Int.self, forKey: .feedbackOff) ?? 0
        feedbackChannel = try c.decodeIfPresent(Int.self, forKey: .feedbackChannel)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Estándar"
    }

    /// Akai APC mini mk2: faders 1–8 → executors, 9 → master; bottom pad row → executor GO,
    /// second row → flash, scene buttons → GO, Atrás, Off, Clear, Tap, Blackout, Strobe, Blinder.
    public static let apcMiniMk2 = MIDIMap(mappings: [
        MIDIMapping(.master, MIDITrigger(.controller, number: 56)),
        MIDIMapping(.go, MIDITrigger(.note, number: 112)),
        MIDIMapping(.back, MIDITrigger(.note, number: 113)),
        MIDIMapping(.off, MIDITrigger(.note, number: 114)),
        MIDIMapping(.clear, MIDITrigger(.note, number: 115)),
        MIDIMapping(.tap, MIDITrigger(.note, number: 116)),
        MIDIMapping(.blackout, MIDITrigger(.note, number: 117)),
        MIDIMapping(.strobe, MIDITrigger(.note, number: 118)),
        MIDIMapping(.blinder, MIDITrigger(.note, number: 119)),
        MIDIMapping(.chase, MIDITrigger(.note, number: 122)),
    ] + (1...8).flatMap { n in [
        MIDIMapping(.execLevel(n), MIDITrigger(.controller, number: 47 + n)),
        MIDIMapping(.execGo(n), MIDITrigger(.note, number: n - 1)),
        MIDIMapping(.execFlash(n), MIDITrigger(.note, number: 7 + n)),
        MIDIMapping(.execOff(n), MIDITrigger(.note, number: 99 + n)),
    ] }, name: "APC mini mk2", feedbackOn: 21, feedbackOff: 0, feedbackChannel: 7)

    /// Feedback message for a mapping's lit state, or nil if it has no button.
    public func feedbackMessage(for mapping: MIDIMapping, lit: Bool) -> [UInt8]? {
        guard feedback, let t = mapping.trigger, !mapping.target.isContinuous else { return nil }
        let channel = UInt8(min(max((feedbackChannel ?? t.channel) - 1, 0), 15))
        let value = UInt8(clamping: lit ? feedbackOn : feedbackOff) & 0x7F
        return [(t.kind == .note ? 0x90 : 0xB0) | channel, UInt8(t.number & 0x7F), value]
    }

    /// Notes 60–66 for the main buttons, CC 7 for the master, CC 1–4 / notes 36–39 for executors 1–4. All on channel 1.
    public static let standard = MIDIMap(mappings: [
        MIDIMapping(.go, MIDITrigger(.note, number: 60)),
        MIDIMapping(.back, MIDITrigger(.note, number: 61)),
        MIDIMapping(.off, MIDITrigger(.note, number: 62)),
        MIDIMapping(.clear, MIDITrigger(.note, number: 63)),
        MIDIMapping(.tap, MIDITrigger(.note, number: 64)),
        MIDIMapping(.highlight, MIDITrigger(.note, number: 65)),
        MIDIMapping(.blackout, MIDITrigger(.note, number: 66)),
        MIDIMapping(.master, MIDITrigger(.controller, number: 7)),
    ] + (1...4).flatMap { n in [
        MIDIMapping(.execGo(n), MIDITrigger(.note, number: 35 + n)),
        MIDIMapping(.execLevel(n), MIDITrigger(.controller, number: n)),
    ] })

    public func action(for e: MIDIEvent) -> RemoteAction? {
        guard let mapping = mappings.first(where: { $0.trigger?.matches(e) == true }) else { return nil }
        let amount = Double(e.value) / 127
        if mapping.target.isContinuous {
            switch mapping.target {
            case .master: return .master(amount)
            case .execLevel(let n): return .level(list: n, amount)
            case .speed: return .speed(amount * 2)
            default: return nil
            }
        }
        // Buttons: note on, or a controller pushed past half.
        let pressed = e.kind == .noteOn || (e.kind == .controlChange && e.value >= 64)
        if mapping.target.isMomentary {
            switch mapping.target {
            case .execFlash(let n): return .flash(list: n, pressed)
            case .strobe: return .strobe(pressed ? .sixteenth : nil)
            case .blinder: return .blinder(pressed)
            case .chase: return .chase(pressed ? .eighth : nil)
            case .pulse: return .pulse(pressed ? .quarter : nil)
            case .sparkle: return .sparkle(pressed ? .eighth : nil)
            case .kill: return .kill(pressed)
            case .colorFlash(let c): return .colorFlash(pressed ? c : nil)
            default: return nil
            }
        }
        guard pressed else { return nil }
        switch mapping.target {
        case .go: return .go(list: nil)
        case .back: return .back(list: nil)
        case .off: return .off(list: nil)
        case .clear: return .clear
        case .tap: return .tap
        case .blackout: return .blackout(nil)
        case .highlight: return .highlight(nil)
        case .execGo(let n): return .go(list: n)
        case .execOff(let n): return .off(list: n)
        case .execBack(let n): return .back(list: n)
        case .preset(let f, let n): return .preset(feature: f, number: n)
        case .group(let n): return .group(n)
        case .master, .execLevel, .execFlash, .strobe, .blinder, .chase, .speed,
             .pulse, .sparkle, .kill, .colorFlash: return nil
        }
    }
}

// MARK: - MIDI learn and feedback shared by the Mac and the iPad

extension MIDIMap {
    /// Assigns `trigger` to `target`: one control per target, and a control drives only one target.
    public mutating func assign(_ target: MIDITarget, to trigger: MIDITrigger) {
        for i in mappings.indices where mappings[i].trigger == trigger { mappings[i].trigger = nil }
        if let i = mappings.firstIndex(where: { $0.target == target }) {
            mappings[i].trigger = trigger
        } else {
            mappings.append(MIDIMapping(target, trigger))
        }
    }

    public mutating func clear(_ target: MIDITarget) {
        guard let i = mappings.firstIndex(where: { $0.target == target }) else { return }
        mappings[i].trigger = nil
    }

    public func trigger(for target: MIDITarget) -> MIDITrigger? {
        mappings.first { $0.target == target }?.trigger
    }

    /// The map's preset maps, for pickers.
    public static let presets: [MIDIMap] = [.standard, .apcMiniMk2]
}

extension MIDITrigger {
    /// The control an event came from (for learning).
    public init(_ event: MIDIEvent) {
        self.init(event.kind == .controlChange ? .controller : .note, channel: event.channel, number: event.number)
    }
}

extension RemoteStatus {
    /// Whether a mapped button's LED should be lit, from the console's feedback (the iPad has no ShowController).
    public func isLit(_ target: MIDITarget) -> Bool {
        func exec(_ n: Int) -> Executor? { executors.indices.contains(n - 1) ? executors[n - 1] : nil }
        switch target {
        case .go: return exec(selectedList)?.active ?? false
        case .blackout: return blackout
        case .highlight: return highlight
        case .execGo(let n): return exec(n)?.active ?? false
        case .execFlash(let n): return exec(n)?.flash ?? false
        case .strobe: return strobe > 0
        case .blinder: return blinder
        case .chase: return chase > 0
        case .group(let n): return groups.indices.contains(n - 1) && groups[n - 1].active
        case .preset(let f, let n):
            guard presets.indices.contains(f - 1), presets[f - 1].indices.contains(n - 1) else { return false }
            return presets[f - 1][n - 1].active
        case .tap, .back, .off, .clear, .master, .execLevel, .execOff, .execBack, .speed,
             .pulse, .sparkle, .kill, .colorFlash: return false
        }
    }

    /// Every target a map can hold for this show: the main buttons, then per executor, groups and presets.
    public var midiTargets: [MIDITarget] {
        var t: [MIDITarget] = [.go, .back, .off, .clear, .tap, .blackout, .highlight, .master, .speed, .strobe, .blinder, .chase,
                               .pulse, .sparkle, .kill]
        t += FlashColor.allCases.map { .colorFlash($0) }
        for n in 1...max(executors.count, 1) {
            t += [.execGo(n), .execBack(n), .execOff(n), .execFlash(n), .execLevel(n)]
        }
        t += groups.indices.map { .group($0 + 1) }
        for (f, pool) in presets.enumerated() { t += pool.indices.map { .preset(f + 1, $0 + 1) } }
        return t
    }
}
