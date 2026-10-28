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
    case fxOff
    /// The sender wants state feedback.
    case subscribe
}

// MARK: - OSC

public enum OSCArgument: Equatable, Sendable {
    case int(Int32)
    case float(Float)
    case string(String)
    case bool(Bool)

    public var number: Double? {
        switch self {
        case .int(let v): Double(v)
        case .float(let v): Double(v)
        case .bool(let v): v ? 1 : 0
        case .string(let s): Double(s)
        }
    }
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
        case "bpm": return first.map { .setBPM($0) }
        case "master": return level(first).map { .master($0) }
        case "blackout": return .blackout(toggle())
        case "highlight": return .highlight(toggle())
        case "blinder": return .blinder(toggle())
        case "strobe", "chase":
            // Argument: note length (4, 8, 16…); 0 or no argument turns it off.
            let division = first.flatMap { BeatDivision(denominator: Int($0)) }
            return parts[1].lowercased() == "strobe" ? .strobe(division) : .chase(division)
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

/// What Foton reports back to OSC clients (Companion feedbacks and variables).
public struct RemoteStatus: Equatable, Sendable {
    public struct Executor: Equatable, Sendable {
        public var name: String
        public var cueNumber: String
        public var cueName: String
        public var level: Double
        public var active: Bool

        public init(name: String, cueNumber: String, cueName: String, level: Double, active: Bool) {
            self.name = name
            self.cueNumber = cueNumber
            self.cueName = cueName
            self.level = level
            self.active = active
        }
    }

    public var show = ""
    public var timecode = ""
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

    public init() {}

    /// Every value as an OSC message under /foton/state.
    public func messages() -> [OSCMessage] {
        var m: [OSCMessage] = [
            OSCMessage("/foton/state/show", [.string(show)]),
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
            ]
        }
        return m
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
        }
    }

    /// Faders map the whole range; buttons fire when pressed.
    public var isContinuous: Bool {
        switch self {
        case .master, .execLevel: true
        default: false
        }
    }

    /// Held buttons: act on press and on release.
    public var isMomentary: Bool {
        switch self {
        case .execFlash, .strobe, .blinder, .chase: true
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
        case .master, .execLevel, .execFlash, .strobe, .blinder, .chase: return nil
        }
    }
}
