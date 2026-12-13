import CoreMIDI
import Foundation

// MARK: - iCON P1-M control surface
// One self-contained file (Foundation + CoreMIDI only) shared verbatim by
// R3NE, R3NE Server and Foton: keep it free of app types.
//
//   P1M          the wire protocol (Mackie Control + the SysEx frames): pure
//                encode / decode, no state.
//   P1MDevice    the CoreMIDI link to "iCON P1-M Port 1": hot-plug, its own
//                client, events delivered on the main queue.
//   P1MSurface   what the app WANTS shown (strips, faders, lights); only the
//                differences are sent; a fader the user moves is echoed back
//                at once and never fought.
//
// The device must be in its Mackie Control mode. Layout of the wire:
//   faders      pitch bend, channel = strip (0-7, 8 = master), 14 bit
//   fader touch notes 104-112
//   encoders    CC 16-23 relative (bit 6 = counter-clockwise, low bits = clicks)
//   buttons     notes (see P1M.Button); lights = the same note back
//   strip text  SysEx F0 00 00 66 14 12 <offset> <ascii…> F7 (2 rows of 56)
//   strip colour SysEx F0 00 02 4E 16 14 <r g b>×8 F7 (iCON extension)

enum P1M {
    static let strips = 8
    static let masterFader = 8
    static let cellWidth = 7                    // characters per strip, per row
    static let portName = "iCON P1-M Port 1"

    // MARK: Buttons (note numbers)

    enum Button {
        static func rec(_ strip: Int) -> UInt8 { UInt8(strip) }
        static func solo(_ strip: Int) -> UInt8 { UInt8(8 + strip) }
        static func mute(_ strip: Int) -> UInt8 { UInt8(16 + strip) }
        static func select(_ strip: Int) -> UInt8 { UInt8(24 + strip) }
        static func encoderPush(_ strip: Int) -> UInt8 { UInt8(32 + strip) }
        static func function(_ n: Int) -> UInt8 { UInt8(54 + n) }     // F1 = 0 … F8 = 7
        static func touch(_ fader: Int) -> UInt8 { UInt8(104 + fader) }
        static let bankLeft: UInt8 = 46, bankRight: UInt8 = 47
        static let channelLeft: UInt8 = 48, channelRight: UInt8 = 49
        static let flip: UInt8 = 50, global: UInt8 = 51
        static let rewind: UInt8 = 91, forward: UInt8 = 92, stop: UInt8 = 93, play: UInt8 = 94, record: UInt8 = 95
        static let up: UInt8 = 96, down: UInt8 = 97, left: UInt8 = 98, right: UInt8 = 99
        static let zoom: UInt8 = 100, scrub: UInt8 = 101
    }

    // MARK: In

    enum Event: Equatable {
        case fader(Int, Float)                  // strip (8 = master), 0…1
        case touch(Int, Bool)
        case encoder(Int, Int)                  // strip, clicks (+ clockwise)
        case jog(Int)
        case button(UInt8, Bool)                // note, pressed
        case pad(Int, Bool)                     // a touchscreen button on the pad channel (P1MTouch.Button.pad)
    }

    /// The MIDI channel of the touchscreen buttons that are not Mackie notes:
    /// 128 numbers of their own, clear of every physical button.
    static let padChannel: UInt8 = 1

    static func decode(_ status: UInt8, _ d1: UInt8, _ d2: UInt8) -> Event? {
        let ch = Int(status & 0x0F)
        switch status & 0xF0 {
        case 0xE0:
            guard ch <= masterFader else { return nil }
            return .fader(ch, Float(Int(d2) << 7 | Int(d1)) / 16383)
        case 0x90, 0x80:
            let down = status & 0xF0 == 0x90 && d2 > 0
            if ch == Int(padChannel) { return .pad(Int(d1), down) }
            if (104...112).contains(d1) { return .touch(Int(d1) - 104, down) }
            return .button(d1, down)
        case 0xB0:
            let clicks = Int(d2 & 0x3F) * (d2 & 0x40 != 0 ? -1 : 1)
            if (16...23).contains(d1) { return .encoder(Int(d1) - 16, clicks) }
            if d1 == 60 { return .jog(clicks) }
            return nil
        default:
            return nil
        }
    }

    // MARK: Out

    static func fader(_ index: Int, _ value: Float) -> [UInt8] {
        let v = Int((min(max(value, 0), 1) * 16383).rounded())
        return [0xE0 | UInt8(index), UInt8(v & 0x7F), UInt8(v >> 7)]
    }

    enum Light: UInt8 { case off = 0, blink = 1, on = 127 }
    static func light(_ note: UInt8, _ state: Light) -> [UInt8] { [0x90, note, state.rawValue] }

    enum Ring: UInt8 { case dot = 0, pan = 1, bar = 2, spread = 3 }
    /// The LED ring around an encoder: `value` 0…1 (nil = dark).
    static func ring(_ strip: Int, _ mode: Ring, _ value: Float?) -> [UInt8] {
        let pos = value.map { UInt8(1 + (min(max($0, 0), 1) * 10).rounded()) } ?? 0
        return [0xB0, 0x30 + UInt8(strip), mode.rawValue << 4 | pos]
    }

    /// A strip's level meter: 0…1 (the device lets it fall by itself).
    static func meter(_ strip: Int, _ level: Float) -> [UInt8] {
        [0xD0, UInt8(strip) << 4 | UInt8((min(max(level, 0), 1) * 12).rounded())]
    }

    static func ascii(_ text: String, width: Int) -> [UInt8] {
        var out = text.unicodeScalars.prefix(width).map { s -> UInt8 in
            (0x20...0x7E).contains(s.value) ? UInt8(s.value) : (fold[s] ?? 0x3F)
        }
        while out.count < width { out.append(0x20) }
        return out
    }
    private static let fold: [Unicode.Scalar: UInt8] = [
        "á": 0x61, "é": 0x65, "í": 0x69, "ó": 0x6F, "ú": 0x75, "ñ": 0x6E, "ü": 0x75,
        "Á": 0x41, "É": 0x45, "Í": 0x49, "Ó": 0x4F, "Ú": 0x55, "Ñ": 0x4E, "°": 0x2A, "−": 0x2D, "–": 0x2D,
    ]

    /// Text at `offset` (0…111: row 0 = 0…55, row 1 = 56…111).
    static func text(offset: Int, _ bytes: [UInt8], model: UInt8 = 0x14) -> [UInt8] {
        [0xF0, 0x00, 0x00, 0x66, model, 0x12, UInt8(offset)] + bytes + [0xF7]
    }

    /// One strip's cell of a row.
    static func cell(strip: Int, row: Int, _ value: String, model: UInt8 = 0x14) -> [UInt8] {
        text(offset: row * 56 + strip * cellWidth, ascii(value, width: cellWidth), model: model)
    }

    struct Color: Equatable {
        var r: UInt8, g: UInt8, b: UInt8                      // 0…255
        static let off = Color(r: 0, g: 0, b: 0)
        static let white = Color(r: 255, g: 255, b: 255)
    }

    /// The eight strips' colours, always all eight.
    static func colors(_ list: [Color]) -> [UInt8] {
        var out: [UInt8] = [0xF0, 0x00, 0x02, 0x4E, 0x16, 0x14]
        for i in 0..<strips {
            let c = i < list.count ? list[i] : .off
            out += [c.r >> 1, c.g >> 1, c.b >> 1]
        }
        return out + [0xF7]
    }

    /// The 10 digits of the time display, right to left as the device counts
    /// them: `text` is drawn left to right, padded with spaces. A "." or ":"
    /// takes no digit: it lights the dot of the digit before it (bit 6).
    static func timeDisplay(_ value: String) -> [[UInt8]] {
        var digits = ""
        var dots = Set<Int>()
        for ch in value {
            if ch == "." || ch == ":" {
                if !digits.isEmpty { dots.insert(digits.count - 1) }
            } else {
                digits.append(ch)
            }
        }
        let chars = Array(ascii(digits, width: 10))
        return chars.enumerated().map { i, c in
            // 7-segment code: letters fold onto 0x01-0x1A, the rest stays in 0x20-0x3F.
            let code: UInt8 = (0x40...0x5F).contains(c) ? c - 0x40 : (0x60...0x7F).contains(c) ? c - 0x60 : c
            return [0xB0, 0x40 + UInt8(9 - i), code | (dots.contains(i) ? 0x40 : 0)]
        }
    }
}

// MARK: - P1MDevice

/// The CoreMIDI link. Everything here runs on the main queue except the read
/// block, which only parses and hops.
final class P1MDevice {
    var onEvent: ((P1M.Event) -> Void)?
    /// The device appeared (true) or left (false).
    var onConnection: ((Bool) -> Void)?
    /// The desk changed DAW slot (0, 1, 2 = its three DAW buttons). It says so
    /// only when the slot CHANGES: there is no way to ask which one is active.
    var onSlot: ((Int) -> Void)?
    private(set) var connected = false

    private var client = MIDIClientRef()
    private var inPort = MIDIPortRef()
    private var outPort = MIDIPortRef()
    private var source = MIDIEndpointRef()
    private var destination = MIDIEndpointRef()
    // Port 4: the desk's configuration port (touchscreen pages), see P1MTouch.
    private var inPort4 = MIDIPortRef()
    private var source4 = MIDIEndpointRef()
    private var destination4 = MIDIEndpointRef()
    private var configQueue: [[UInt8]] = []
    private var configNext: [[UInt8]]?
    private var configWait: DispatchWorkItem?
    private let portName: String
    private var running = false

    init(portName: String = P1M.portName) { self.portName = portName }

    func start() {
        guard !running else { return }
        running = true
        MIDIClientCreateWithBlock("R3NE P1-M" as CFString, &client) { [weak self] note in
            let id = note.pointee.messageID
            guard id == .msgObjectAdded || id == .msgObjectRemoved || id == .msgSetupChanged else { return }
            DispatchQueue.main.async { self?.rescan() }
        }
        MIDIInputPortCreateWithBlock(client, "in" as CFString, &inPort) { [weak self] list, _ in
            var events = P1MDevice.parse(list)
            guard !events.isEmpty, let self else { return }
            // The motor holds the last position the host gave it, even under
            // a finger: every move is echoed straight back, HERE (a busy main
            // thread would answer late and drag the fader to where it was).
            // Of a burst of moves only the last one per fader goes on.
            var last: [Int: Int] = [:]
            for (n, e) in events.enumerated() {
                if case .fader(let i, let v) = e { self.send(P1M.fader(i, v)); last[i] = n }
            }
            events = events.enumerated().compactMap { n, e in
                if case .fader(let i, _) = e, last[i] != n { return nil }
                return e
            }
            DispatchQueue.main.async { events.forEach { self.onEvent?($0) } }
        }
        MIDIInputPortCreateWithBlock(client, "in4" as CFString, &inPort4) { [weak self] list, _ in
            // `EC 22 <slot << 5 | mode>`: the desk moved to another DAW slot.
            // Anything else is the acknowledgement of a configuration message.
            var slot: Int?
            for packet in list.unsafeSequence() {
                let b = Array(packet.bytes())
                var i = 0
                while i + 2 < b.count {
                    if b[i] == 0xEC, b[i + 1] == 0x22 { slot = Int(b[i + 2] >> 5) }
                    i += 1
                }
            }
            DispatchQueue.main.async {
                if let slot { self?.onSlot?(slot) } else { self?.configAck() }
            }
        }
        MIDIOutputPortCreate(client, "out" as CFString, &outPort)
        rescan()
    }

    func stop() {
        guard running else { return }
        running = false
        if source != 0 { MIDIPortDisconnectSource(inPort, source) }
        MIDIClientDispose(client)
        client = 0; inPort = 0; inPort4 = 0; outPort = 0; source = 0; destination = 0; source4 = 0; destination4 = 0
        configWait?.cancel(); configWait = nil; configQueue = []; configNext = nil
        if connected { connected = false; onConnection?(false) }
    }

    private static func name(_ object: MIDIObjectRef) -> String {
        var s: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(object, kMIDIPropertyDisplayName, &s)
        return (s?.takeRetainedValue() as String?) ?? ""
    }

    private func rescan() {
        guard running else { return }
        var src = MIDIEndpointRef(), dst = MIDIEndpointRef()
        for i in 0..<MIDIGetNumberOfSources() where Self.name(MIDIGetSource(i)) == portName { src = MIDIGetSource(i); break }
        for i in 0..<MIDIGetNumberOfDestinations() where Self.name(MIDIGetDestination(i)) == portName { dst = MIDIGetDestination(i); break }
        if src != source {
            if source != 0 { MIDIPortDisconnectSource(inPort, source) }
            source = src
            if src != 0 { MIDIPortConnectSource(inPort, src, nil) }
        }
        destination = dst
        let name4 = String(portName.dropLast()) + "4"
        var src4 = MIDIEndpointRef(), dst4 = MIDIEndpointRef()
        for i in 0..<MIDIGetNumberOfSources() where Self.name(MIDIGetSource(i)) == name4 { src4 = MIDIGetSource(i); break }
        for i in 0..<MIDIGetNumberOfDestinations() where Self.name(MIDIGetDestination(i)) == name4 { dst4 = MIDIGetDestination(i); break }
        if src4 != source4 {
            if source4 != 0 { MIDIPortDisconnectSource(inPort4, source4) }
            source4 = src4
            if src4 != 0 { MIDIPortConnectSource(inPort4, src4, nil) }
        }
        destination4 = dst4
        let now = src != 0 && dst != 0
        if now != connected {
            connected = now
            onConnection?(now)
        }
    }

    /// Channel messages only: the device's own SysEx replies are skipped.
    private static func parse(_ list: UnsafePointer<MIDIPacketList>) -> [P1M.Event] {
        var out: [P1M.Event] = []
        for packet in list.unsafeSequence() {
            let bytes = packet.bytes()
            var i = 0
            while i < bytes.count {
                let status = bytes[i]
                guard status & 0x80 != 0, status < 0xF0 else { i += 1; continue }
                let length = (status & 0xF0 == 0xC0 || status & 0xF0 == 0xD0) ? 2 : 3
                guard i + length <= bytes.count else { break }
                if length == 3, let e = P1M.decode(status, bytes[i + 1], bytes[i + 2]) { out.append(e) }
                i += length
            }
        }
        return out
    }

    func send(_ bytes: [UInt8]) { send(bytes, to: destination) }

    /// A prepared transfer for the configuration port (P1MTouch.transfer): one
    /// message at a time, each SysEx waiting for the desk's acknowledgement. A
    /// transfer asked for while one is running replaces whatever was waiting.
    func sendConfig(_ messages: [[UInt8]]) {
        guard connected, destination4 != 0 else { return }
        if !configQueue.isEmpty || configWait != nil { configNext = messages; return }
        configQueue = messages
        pumpConfig()
    }

    private func pumpConfig() {
        while !configQueue.isEmpty {
            let m = configQueue.removeFirst()
            send(m, to: destination4)
            if m.first == 0xF0 {
                // No acknowledgement: the desk is not listening, drop the rest.
                let w = DispatchWorkItem { [weak self] in
                    self?.configWait = nil
                    self?.configQueue = []
                    self?.finishConfig()
                }
                configWait = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
                return
            }
        }
        finishConfig()
    }

    private func configAck() {
        guard let w = configWait else { return }
        w.cancel()
        configWait = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { [weak self] in self?.pumpConfig() }
    }

    private func finishConfig() {
        guard configWait == nil, configQueue.isEmpty, let next = configNext else { return }
        configNext = nil
        sendConfig(next)
    }

    private func send(_ bytes: [UInt8], to destination: MIDIEndpointRef) {
        guard connected, destination != 0, !bytes.isEmpty else { return }
        let size = MemoryLayout<MIDIPacketList>.size + bytes.count
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<MIDIPacketList>.alignment)
        defer { raw.deallocate() }
        let list = raw.assumingMemoryBound(to: MIDIPacketList.self)
        let packet = MIDIPacketListInit(list)
        _ = MIDIPacketListAdd(list, size, packet, 0, bytes.count, bytes)
        MIDISend(outPort, destination, list)
    }
}

// MARK: - P1MSurface

/// The state the app wants on the device. Set anything as often as you like
/// (every frame is fine); `flush()` — call it at ~30 Hz — sends what changed.
final class P1MSurface {
    let device: P1MDevice
    /// A control the user moved. Faders arrive only while touched or moving.
    var onEvent: ((P1M.Event) -> Void)?
    var isConnected: Bool { device.connected }
    /// The DAW slot of the desk this app owns (0, 1, 2) and the DAW mode that
    /// slot holds, whose touchscreen page the app rewrites (P1MTouch.Mode).
    /// The desk is shared: while it is on another slot this surface hears
    /// nothing and leaves the touchscreen alone.
    let slot: Int
    let mode: UInt8
    private(set) var isActive = true
    /// The slot the desk last reported, shared by every app on this Mac (the
    /// desk only says it when it changes, so an app starting later reads it here).
    private static let shared = UserDefaults(suiteName: "io.r3ne.p1m")

    private var wantText = [[String]](repeating: [String](repeating: "", count: P1M.strips), count: 2)
    private var sentText = [[String?]](repeating: [String?](repeating: nil, count: P1M.strips), count: 2)
    private var wantColor = [P1M.Color](repeating: .off, count: P1M.strips)
    private var sentColor: [P1M.Color]?
    private var wantFader = [Float?](repeating: nil, count: 9)
    private var sentFader = [Int?](repeating: nil, count: 9)
    private var touched = [Bool](repeating: false, count: 9)
    private var releasedAt = [Double](repeating: 0, count: 9)
    private var wantLight: [UInt8: P1M.Light] = [:]
    private var sentLight: [UInt8: P1M.Light] = [:]
    private var wantPad: [UInt8: P1M.Light] = [:]
    private var sentPad: [UInt8: P1M.Light] = [:]
    private var wantRing = [UInt8](repeating: 0, count: P1M.strips)
    private var sentRing = [UInt8?](repeating: nil, count: P1M.strips)
    private var wantTime = ""
    private var sentTime: String?
    private var wantPage: [P1MTouch.Button?]?
    private var sentPage: [P1MTouch.Button?]?
    private var pageSentAt = 0.0

    /// Each DAW slot of the desk talks on its own USB port (slot 0 = Port 1 …),
    /// so an app only ever hears the desk while the desk is on its slot.
    init(slot: Int = 0, mode: UInt8 = P1MTouch.Mode.bitwig) {
        self.slot = slot
        self.mode = mode
        self.device = P1MDevice(portName: "iCON P1-M Port \(slot + 1)")
        if let known = Self.shared?.object(forKey: "slot") as? Int { isActive = known == slot }
        device.onEvent = { [weak self] in self?.receive($0) }
        device.onConnection = { [weak self] on in if on { self?.resend() } }
        device.onSlot = { [weak self] s in
            guard let self else { return }
            Self.shared?.set(s, forKey: "slot")
            let was = isActive
            isActive = s == self.slot
            // The desk comes back showing another app's state; its touchscreen
            // page is stored per mode and is still there.
            if isActive, !was { let page = sentPage; resend(); sentPage = page }
        }
    }

    func start() { device.start() }

    /// Dark and quiet, then let go of the device.
    func stop() {
        clear()
        flush()
        device.stop()
    }

    // MARK: What to show

    func setText(strip: Int, row: Int, _ text: String) {
        guard (0..<P1M.strips).contains(strip), (0...1).contains(row) else { return }
        wantText[row][strip] = text
    }

    func setColor(strip: Int, _ color: P1M.Color) {
        guard (0..<P1M.strips).contains(strip) else { return }
        wantColor[strip] = color
    }

    /// Where a motor fader should sit (0…1; nil = leave it alone).
    func setFader(_ index: Int, _ value: Float?) {
        guard (0...P1M.masterFader).contains(index) else { return }
        wantFader[index] = value
    }

    func setLight(_ note: UInt8, _ state: P1M.Light) { wantLight[note] = state }
    func setLight(_ note: UInt8, on: Bool) { wantLight[note] = on ? .on : .off }
    /// The light of a touchscreen button on the pad channel (P1MTouch.Button.pad).
    func setPadLight(_ index: Int, on: Bool) { wantPad[UInt8(index & 0x7F)] = on ? .on : .off }

    func setRing(strip: Int, _ mode: P1M.Ring = .bar, _ value: Float?) {
        guard (0..<P1M.strips).contains(strip) else { return }
        wantRing[strip] = P1M.ring(strip, mode, value)[2]
    }

    func setTime(_ text: String) { wantTime = text }

    /// The touchscreen's pages, one after another: 16 buttons each, left to
    /// right and top to bottom, up to five pages (nil = an empty button; pages
    /// not given keep the mode's own). The desk STORES it, so it is sent only
    /// when it changes and at most once a second: set it per song, not per frame.
    func setTouchPage(_ buttons: [P1MTouch.Button?]) { wantPage = buttons }

    func meter(strip: Int, _ level: Float) {
        guard (0..<P1M.strips).contains(strip) else { return }
        device.send(P1M.meter(strip, level))
    }

    /// Blank everything (texts, colours, lights, rings); faders stay put.
    func clear() {
        for row in 0...1 { for s in 0..<P1M.strips { wantText[row][s] = "" } }
        wantColor = .init(repeating: .off, count: P1M.strips)
        for k in wantLight.keys { wantLight[k] = .off }
        wantRing = .init(repeating: 0, count: P1M.strips)
        wantFader = .init(repeating: nil, count: 9)
        wantTime = ""
    }

    /// Forget what the device has: the next flush sends everything.
    func resend() {
        sentText = .init(repeating: .init(repeating: nil, count: P1M.strips), count: 2)
        sentColor = nil
        sentFader = .init(repeating: nil, count: 9)
        sentLight.removeAll()
        sentPad.removeAll()
        sentRing = .init(repeating: nil, count: P1M.strips)
        sentTime = nil
        sentPage = nil
    }

    // MARK: Flush

    func flush(now: Double = ProcessInfo.processInfo.systemUptime) {
        guard device.connected else { return }
        for row in 0...1 {
            for s in 0..<P1M.strips where sentText[row][s] != wantText[row][s] {
                sentText[row][s] = wantText[row][s]
                device.send(P1M.cell(strip: s, row: row, wantText[row][s]))
            }
        }
        if sentColor != wantColor {
            sentColor = wantColor
            device.send(P1M.colors(wantColor))
        }
        for i in 0...P1M.masterFader {
            // A finger on the fader wins (its moves are echoed in `receive`);
            // the app's value goes only once it has been still for a moment.
            // (A touch with no news for 2 s is over: this desk sometimes
            // never sends the release.)
            guard let v = wantFader[i], !(touched[i] && now - releasedAt[i] < 2), now - releasedAt[i] > 0.3 else { continue }
            let q = Int((min(max(v, 0), 1) * 1023).rounded())      // 10 bit: the motors' real resolution
            if sentFader[i] != q {
                sentFader[i] = q
                device.send(P1M.fader(i, Float(q) / 1023))
            }
        }
        for (note, state) in wantLight where sentLight[note] != state {
            sentLight[note] = state
            device.send(P1M.light(note, state))
        }
        for (note, state) in wantPad where sentPad[note] != state {
            sentPad[note] = state
            device.send([0x90 | P1M.padChannel, note, state.rawValue])
        }
        for s in 0..<P1M.strips where sentRing[s] != wantRing[s] {
            sentRing[s] = wantRing[s]
            device.send([0xB0, 0x30 + UInt8(s), wantRing[s]])
        }
        if sentTime != wantTime {
            sentTime = wantTime
            P1M.timeDisplay(wantTime).forEach(device.send)
        }
        // Writing the page also brings the desk to this slot: only while it is here.
        if isActive, let page = wantPage, sentPage != page, now - pageSentAt > 1 {
            sentPage = page
            pageSentAt = now
            device.sendConfig(P1MTouch.transfer(page: page, slot: slot, mode: mode))
        }
    }

    private func receive(_ event: P1M.Event) {
        isActive = true                          // it only talks on this port while on this slot
        let now = ProcessInfo.processInfo.systemUptime
        switch event {
        case .touch(let i, let down):
            touched[i] = down
            releasedAt[i] = now
            if !down { sentFader[i] = nil }              // the motor is re-seated where the app says
        case .fader(let i, let v):
            // (P1MDevice has already echoed the move to the motor.)
            _ = v
            sentFader[i] = nil
            releasedAt[i] = now
        default:
            break
        }
        onEvent?(event)
    }
}

// MARK: - P1MTouch
// The touchscreen's button pages, as the desk's own editor (iMap) writes them
// to its configuration port (port 4). One transfer is the whole layout of a
// DAW mode: start, 9 messages of control assignments (28 controls each, 8
// bytes a control), 8 messages of names (10 buttons each: a centring code + 2
// lines of 8 characters), end; the desk answers each with a note on channel 11.
// `template` is the Bitwig mode as iMap sent it to this desk (the transfer
// writes THAT mode: the desk must be in its Bitwig mode to show the page);
// `transfer` replaces the first page — buttons 1-16 — and leaves the rest.

enum P1MTouch {
    struct Button: Equatable {
        var note: UInt8
        /// 0 = a Mackie note (it reaches the app as `.button`).
        var channel: UInt8 = 0
        var line1: String
        var line2: String = ""

        /// A label on up to two lines of 8: broken at a space when there is one.
        init(note: UInt8, channel: UInt8 = 0, label: String) {
            self.note = note
            self.channel = channel
            let t = label.trimmingCharacters(in: .whitespaces)
            if t.count <= 8 { line1 = t; return }
            if let cut = t.prefix(9).lastIndex(of: " ") ?? t.firstIndex(of: " ") {
                line1 = String(t[..<cut].prefix(8))
                line2 = String(t[t.index(after: cut)...].trimmingCharacters(in: .whitespaces).prefix(8))
            } else {
                line1 = String(t.prefix(8))
                line2 = String(t.dropFirst(8).prefix(8))
            }
        }

        /// Button `index` of the pad channel: it reaches the app as `.pad(index, …)`
        /// and its light is `setPadLight(index, …)`.
        static func pad(_ index: Int, label: String) -> Button {
            Button(note: UInt8(index & 0x7F), channel: P1M.padChannel, label: label)
        }
    }

    /// How many buttons the touchscreen holds: five pages of 16.
    static let buttons = 80

    /// Code + 16 characters: each line centred in its 8 (an odd gap leans
    /// left, and the code tells the desk to shift it half a character).
    static func name(_ line1: String, _ line2: String) -> [UInt8] {
        func fit(_ s: String) -> [UInt8] {
            let a = P1M.ascii(s.trimmingCharacters(in: .whitespaces), width: 8)
            let n = s.trimmingCharacters(in: .whitespaces).prefix(8).count
            let pad = n % 2 == 0 ? (8 - n) / 2 : (8 - n) / 2
            return [UInt8](repeating: 0x20, count: pad) + a.prefix(n) + [UInt8](repeating: 0x20, count: 8 - pad - n)
        }
        let a = min(line1.trimmingCharacters(in: .whitespaces).count, 8)
        let b = min(line2.trimmingCharacters(in: .whitespaces).count, 8)
        let code: UInt8 = a == 0 && b == 0 ? 7
            : b == 0 ? (a == 8 ? 2 : a % 2 == 1 ? 1 : 3)
            : 4 | (a % 2 == 0 ? 2 : 0) | (b % 2 == 0 ? 1 : 0)
        return [code] + fit(line1) + fit(line2)
    }

    /// The desk's DAW modes (iMap's list); each of its three slots holds one.
    enum Mode {
        static let bitwig: UInt8 = 1, cubase: UInt8 = 2, proTools: UInt8 = 3, logic: UInt8 = 4, live: UInt8 = 5
    }

    /// The transfer that writes `page` as the first touchscreen pages of `mode`
    /// and puts that mode in `slot` (the rest of the mode is the template's).
    static func transfer(page: [Button?], slot: Int = 0, mode: UInt8 = Mode.bitwig) -> [[UInt8]] {
        var out = template
        var control = 0, label = 0
        for m in out.indices where out[m].first == 0xF0 && out[m].count > 9 {
            // As iMap writes slot 2 / Live: the chunks are addressed to
            // `slot << 5 | mode` and every control carries the slot (its USB
            // port) in the high nibble of its first byte.
            if out[m][5] == 0x25 || out[m][5] == 0x26 { out[m][6] = UInt8(slot) << 5 | mode }
            if out[m][5] == 0x25 {
                for e in 0..<Int(out[m][8]) {
                    defer { control += 1 }
                    guard control < buttons, control < page.count else { continue }
                    let at = 9 + e * 8
                    out[m].replaceSubrange(at..<at + 8, with: page[control].map { [0x09, 0x09, $0.channel, $0.note, 0x7F, 0, 0, 0] }
                        ?? [UInt8](repeating: 0, count: 8))
                }
                for e in 0..<Int(out[m][8]) where (1..<0x10).contains(out[m][9 + e * 8]) { out[m][9 + e * 8] |= UInt8(slot) << 4 }
            } else if out[m][5] == 0x26 {
                for e in 0..<Int(out[m][8]) {
                    defer { label += 1 }
                    guard label < buttons, label < page.count else { continue }
                    let at = 9 + e * 17
                    out[m].replaceSubrange(at..<at + 17, with: name(page[label]?.line1 ?? "", page[label]?.line2 ?? ""))
                }
            }
        }
        return out
    }

    /// The captured transfer, message by message.
    static let template: [[UInt8]] = {
        let bytes = [UInt8](Data(base64Encoded: templateBase64) ?? Data())
        var out: [[UInt8]] = []
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0xF0, let end = bytes[i...].firstIndex(of: 0xF7) {
                out.append(Array(bytes[i...end]))
                i = end + 1
            } else {
                out.append(Array(bytes[i..<min(i + 3, bytes.count)]))
                i += 3
            }
        }
        return out
    }()

    private static let templateBase64 =
        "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" +
        "CwARQAAAAAsLABJAAAAACwsAE0AAAAALCwAUQAAAAAsLABVAAAAACwsAFkAAAAALCwAXQAAAAAkJACB/AAAACQkAIX8AAAAJCQAifwAAAAkJACN/AAAA9/Ad" +
        "AxAHJQEJHAkJACR/AAAACQkAJX8AAAAJCQAmfwAAAAkJACd/AAAACwsAEEAAAAALCwARQAAAAAsLABJAAAAACwsAE0AAAAALCwAUQAAAAAsLABVAAAAACwsA" +
        "FkAAAAALCwAXQAAAAAkJACB/AAAACQkAIX8AAAAJCQAifwAAAAkJACN/AAAACQkAJH8AAAAJCQAlfwAAAAkJACZ/AAAACQkAJ38AAAALCwAQQAAAAAsLABFA" +
        "AAAACwsAEkAAAAALCwATQAAAAAsLABRAAAAACwsAFUAAAAALCwAWQAAAAAsLABdAAAAA9/AdAxAHJgEBCgEgIFBhbiAgICAgICAgICAgAyAgU2VuZCAgICAg" +
        "ICAgICADIERldmljZSAgICAgICAgIAEgIEVRKyAgICAgICAgICAgBCBUcmFjayAgUmVtb3RlcyAEUHJvamVjdCBSZW1vdGVzIAUgVHJhY2sgICAgVmlldyAg" +
        "ByBHbG9iYWwgICBWaWV3ICADICBVbmRvICAgICAgICAgIAQgTmFtZS8gICBWYWx1ZSAg9/AdAxAHJgECCgYgU01QVEUvICBCZWF0cyAgASBTaGlmdCAgICAg" +
        "ICAgICADICBMZWZ0ICAgICAgICAgIAEgUmlnaHQgICAgICAgICAgAyAgIFVwICAgICAgICAgICADICBEb3duICAgICAgICAgIAEgQ2xpY2sgICAgICAgICAg" +
        "ASBUZW1wbyAgICAgICAgICACUHVuY2ggSW4gICAgICAgIAQgUHVuY2ggICAgT3V0ICAg9/AdAxAHJgEDCgVSZXN0b3JlICBBdXRvbS4gB0xhdW5jaGVyIEF1" +
        "dG9tLiABT3ZlcmR1YiAgICAgICAgIAZBcnJhbmdlciBNaXhlciAgByAgQ2xpcCAgTGF1bmNoZXIFICBDdWUgICAgTWFya2VyIAMgR3Jvb3ZlICAgICAgICAg" +
        "ByAgWm9vbSAgICBNZW51ICAHIER1cGxpLSAgIGNhdGUgIAEgQ2xlYXIgICAgICAgICAg9/AdAxAHJgEECgcgICAgICAgICAgICAgICAgByAgICAgICAgICAg" +
        "ICAgICAHICAgICAgICAgICAgICAgIAcgICAgICAgICAgICAgICAgByAgICAgICAgICAgICAgICAHICAgICAgICAgICAgICAgIAcgICAgICAgICAgICAgICAg" +
        "ByAgICAgICAgICAgICAgICAHICAgICAgICAgICAgICAgIAcgICAgICAgICAgICAgICAg9/AdAxAHJgEFCgcgICAgICAgICAgICAgICAgByAgICAgICAgICAg" +
        "ICAgICAHICAgICAgICAgICAgICAgIAcgICAgICAgICAgICAgICAgByAgICAgICAgICAgICAgICAHICAgICAgICAgICAgICAgIAcgICAgICAgICAgICAgICAg" +
        "ByAgICAgICAgICAgICAgICABUG9pbnRlciAgICAgICAgIAcgIFRpbWUgICBTZWxlY3Qg9/AdAxAHJgEGCgEgIFBlbiAgICAgICAgICAgAyBFcmFzZXIgICAg" +
        "ICAgICABIEtuaWZlICAgICAgICAgIAMgUmVuYW1lICAgICAgICAgASBTcGxpdCAgICAgICAgICAHIER1cGxpLSAgIGNhdGUgIAMgIENvcHkgICAgICAgICAg" +
        "ASAgQ3V0ICAgICAgICAgICABIFBhc3RlICAgICAgICAgIAMgRGVsZXRlICAgICAgICAg9/AdAxAHJgEHCgEgR3JvdXAgICAgICAgICAgAVVuZ3JvdXAgICAg" +
        "ICAgICADICBVbmRvICAgICAgICAgIAMgIFJlZG8gICAgICAgICAgAyAgT3BlbiAgICAgICAgICABIENsb3NlICAgICAgICAgIAMgIFF1aXQgICAgICAgICAg" +
        "ASAgTmV3ICAgICAgICAgICADICBTYXZlICAgICAgICAgIAFTYXZlIEFzICAgICAgICAg9/AdAxAHJgEICgFab29tIEluICAgICAgICAgAlpvb20gT3V0ICAg" +
        "ICAgICADIEluc2VydCAgICAgICAgIAcgIEF1dG8gICAgRmFkZSAgBiBTZWxlY3QgICBBbGwgICAGVW5zZWxlY3QgIEFsbCAgIAQgIEFkZCAgICBJbnN0LiAg" +
        "BCAgQWRkICAgIEF1ZGlvICAFICBBZGQgICAgRWZmZWN0IAQgIEFkZCAgICBHcm91cCAg9+9/f+wiAfAdAxAHJFUCSQEtGgAAAPc="
}
