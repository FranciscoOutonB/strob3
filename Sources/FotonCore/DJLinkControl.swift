import Foundation

// Musical key as CDJ-3000s report it, the sync / tempo master control packets (port 50001), and the
// tempo master handoff a player has to play along with. Layouts follow dysentery's "Sync and Tempo
// Master" analysis and Beat Link's VirtualCdj.

// MARK: - Key

/// A track's key. CDJ-3000 status packets carry it at 0x15C (3 bytes) and the key shift at 0x164.
public struct DJKey: Hashable, Sendable {
    /// Pitch class of the tonic: 0 = C … 11 = B.
    public var tonic: Int
    public var isMajor: Bool
    /// Master Tempo off and the tempo left the track between two keys.
    public var offKey = false

    public init(tonic: Int, isMajor: Bool, offKey: Bool = false) {
        self.tonic = (tonic % 12 + 12) % 12
        self.isMajor = isMajor
        self.offKey = offKey
    }

    /// Position on the key-signature circle the player uses: Am and C are 0, B♭m and D♭ are 1… Relative keys share it.
    public var signature: Int { isMajor ? tonic : (tonic + 3) % 12 }

    static let minorAccidentals: [UInt8] = [0, 0xFF, 0, 0, 1, 0, 0xFF, 0, 0, 1, 0, 0xFF]
    static let majorAccidentals: [UInt8] = [0, 0xFF, 0, 0xFF, 0, 0, 1, 0, 0xFF, 0, 0xFF, 0]

    /// The three bytes at 0x15C: signature, major (1) / minor (0), accidental (1 sharp, ff flat, 64 off key).
    public var bytes: [UInt8] {
        let accidental = offKey ? 0x64 : (isMajor ? Self.majorAccidentals : Self.minorAccidentals)[signature]
        return [UInt8(signature), isMajor ? 1 : 0, accidental]
    }

    public init?(bytes b: [UInt8]) {
        guard b.count == 3, b[0] < 12, b[1] <= 1 else { return nil }
        let major = b[1] == 1
        self.init(tonic: major ? Int(b[0]) : Int(b[0]) + 9, isMajor: major, offKey: b[2] == 0x64)
    }

    /// Reads "Am", "F#m", "B♭ minor", "Db", "C major", or Camelot "8A" / "12B" (as rekordbox and tags write keys).
    public init?(name: String) {
        let s = name.trimmingCharacters(in: .whitespaces)
        guard let first = s.first else { return nil }
        if first.isNumber {
            let digits = s.prefix { $0.isNumber }
            guard let n = Int(digits), (1...12).contains(n), let letter = s.dropFirst(digits.count).first?.uppercased() else { return nil }
            switch letter {
            case "A": self.init(tonic: 9 + (n - 8) * 7, isMajor: false) // 8A = Am, +7 semitones per step
            case "B": self.init(tonic: (n - 8) * 7, isMajor: true)       // 8B = C
            default: return nil
            }
            return
        }
        let letters: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
        guard let base = letters[Character(first.uppercased())] else { return nil }
        var rest = Substring(s.dropFirst())
        var tonic = base
        if let a = rest.first, "#♯".contains(a) { tonic += 1; rest = rest.dropFirst() }
        else if let a = rest.first, "b♭".contains(a) { tonic -= 1; rest = rest.dropFirst() }
        let mode = rest.trimmingCharacters(in: .whitespaces).lowercased()
        let minor = mode.hasPrefix("m") && !mode.hasPrefix("maj") || mode == "min"
        guard mode.isEmpty || minor || mode.hasPrefix("maj") else { return nil }
        self.init(tonic: tonic, isMajor: !minor)
    }

    /// "F♯m", "D♭", spelled the way the player does.
    public var name: String {
        let sharps = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        let flats = ["C", "D♭", "D", "E♭", "E", "F", "G♭", "G", "A♭", "A", "B♭", "B"]
        let accidental = (isMajor ? Self.majorAccidentals : Self.minorAccidentals)[signature]
        return (accidental == 1 ? sharps : flats)[tonic] + (isMajor ? "" : "m")
    }

    /// Camelot code ("8A").
    public var camelot: String {
        // Inverse of the init: steps of 7 semitones from 8A / 8B (7 is its own inverse mod 12).
        let steps = ((signature * 7) % 12 + 12) % 12
        return "\((steps + 7) % 12 + 1)\(isMajor ? "B" : "A")"
    }

    public func shifted(by semitones: Int) -> DJKey { DJKey(tonic: tonic + semitones, isMajor: isMajor, offKey: offKey) }

    /// The key heard at `pitch` percent. Master Tempo keeps it; otherwise speed moves it, and between
    /// two keys the player reports "off key".
    public func atTempo(pitch: Double, masterTempo: Bool) -> DJKey {
        guard !masterTempo, pitch > -100 else { return self }
        let semitones = 12 * log2(1 + pitch / 100)
        let nearest = semitones.rounded()
        var key = shifted(by: Int(nearest))
        key.offKey = abs(semitones - nearest) > 0.25
        return key
    }

    /// Key shift (semitones, −5…6) that makes `self` share `target`'s key signature (its key or its relative): key sync.
    public func keySyncShift(to target: DJKey) -> Int {
        let d = ((target.signature - signature) % 12 + 12) % 12
        return d > 6 ? d - 12 : d
    }
}

// MARK: - Control packets

/// Commands players exchange on port 50001.
public enum DJLinkControl: Equatable, Sendable {
    /// Sync control (0x2A) with S = 0x10 / 0x20: turn sync on or off.
    case syncMode(from: Int, on: Bool)
    /// Sync control with S = 0x01: become tempo master.
    case becomeMaster(from: Int)
    /// 0x26: `from` wants to become tempo master (sent to the current master).
    case masterHandoffRequest(from: Int)
    /// 0x27: the master `from` agrees (or not) to hand over (sent back to whoever asked).
    case masterHandoffResponse(from: Int, yielded: Bool)
}

extension DJLink {
    public static func encode(_ control: DJLinkControl, name: String) -> [UInt8] {
        func packet(_ type: UInt8, device: Int, value: Int?) -> [UInt8] {
            var b = header(type: type, name: name, length: value == nil ? 0x28 : 0x2C)
            b[0x1F] = 0x01
            b[0x21] = UInt8(device)
            put(value == nil ? 4 : 8, 2, into: &b, at: 0x22)
            b[0x27] = UInt8(device)
            if let value { b[0x2B] = UInt8(value) }
            return b
        }
        switch control {
        case .syncMode(let from, let on): return packet(0x2A, device: from, value: on ? 0x10 : 0x20)
        case .becomeMaster(let from): return packet(0x2A, device: from, value: 0x01)
        case .masterHandoffRequest(let from): return packet(0x26, device: from, value: nil)
        case .masterHandoffResponse(let from, let yielded): return packet(0x27, device: from, value: yielded ? 1 : 0)
        }
    }

    /// A control packet, or nil if it isn't one.
    public static func parseControl(_ b: [UInt8]) -> DJLinkControl? {
        guard isLink(b), b.count >= 0x28 else { return nil }
        let from = Int(b[0x21])
        switch b[0x0A] {
        case 0x26: return .masterHandoffRequest(from: from)
        case 0x27 where b.count >= 0x2C: return .masterHandoffResponse(from: from, yielded: b[0x2B] == 1)
        case 0x2A where b.count >= 0x2C:
            switch b[0x2B] {
            case 0x01: return .becomeMaster(from: from)
            case 0x10: return .syncMode(from: from, on: true)
            case 0x20: return .syncMode(from: from, on: false)
            default: return nil
            }
        default: return nil
        }
    }
}

// MARK: - Tempo master handoff

/// The tempo master role as seen by a group of local players sharing one network address, following the
/// handoff "dance": ask the current master (0x26), it agrees (0x27) and names us in _M~h~_, we start
/// reporting master, it lets go and bumps its _Sync~n~_.
public struct TempoMasterState: Equatable, Sendable {
    /// Packets to send because of a state change.
    public enum Outgoing: Equatable, Sendable {
        /// Our player `from` asks the master `to` for the role.
        case request(from: Int, to: Int)
        /// Our master `from` agrees to hand the role to `to`.
        case response(from: Int, to: Int)
    }

    /// Which of our players is master (nil: none of ours).
    public private(set) var localMaster: Int?
    /// Another device on the network that reports itself as master.
    public private(set) var remoteMaster: Int?
    /// _M~h~_ of our master: the device it is handing over to.
    public private(set) var yieldingTo: Int?
    /// Our player waiting for the remote master to agree, and that master.
    public private(set) var requesting: (deck: Int, from: Int)?
    /// The remote master agreed; we take over as soon as it names our player in _M~h~_.
    public private(set) var yieldedFrom: (deck: Int, from: Int)?
    /// Our _Sync~n~_.
    public private(set) var syncNumber = 1
    private var largestSeen = 0

    public init(localMaster: Int? = nil) { self.localMaster = localMaster }

    public static func == (a: Self, b: Self) -> Bool {
        a.localMaster == b.localMaster && a.remoteMaster == b.remoteMaster && a.yieldingTo == b.yieldingTo
            && a.requesting?.deck == b.requesting?.deck && a.requesting?.from == b.requesting?.from
            && a.yieldedFrom?.deck == b.yieldedFrom?.deck && a.yieldedFrom?.from == b.yieldedFrom?.from
            && a.syncNumber == b.syncNumber
    }

    /// Our player `deck` wants to be master (its MASTER button, or a "become master" command).
    public mutating func request(_ deck: Int) -> [Outgoing] {
        if localMaster == deck { return [] }
        if let remote = remoteMaster {
            requesting = (deck, remote)
            return [.request(from: deck, to: remote)]
        }
        if localMaster != nil { giveUp() } // between our own players: at once
        localMaster = deck
        requesting = nil
        return []
    }

    /// A handoff request reached us: our master, if we have one, agrees.
    public mutating func receiveRequest(from device: Int) -> [Outgoing] {
        guard let master = localMaster, device != master else { return [] }
        yieldingTo = device
        return [.response(from: master, to: device)]
    }

    public mutating func receiveResponse(from device: Int, yielded: Bool) {
        guard let r = requesting, r.from == device else { return }
        requesting = nil
        if yielded { yieldedFrom = r }
    }

    /// A status packet from another device (never one of ours).
    public mutating func receiveStatus(device: Int, isMaster: Bool, handoffTo: Int?, syncNumber: Int, ours: Set<Int>) {
        largestSeen = max(largestSeen, syncNumber)
        guard isMaster else {
            if remoteMaster == device { remoteMaster = nil }
            return
        }
        if let to = handoffTo {
            // The master names one of ours: requested, or unsolicited (we were synced and playing). Take over.
            if ours.contains(to), localMaster != to {
                localMaster = to
                yieldingTo = nil
                yieldedFrom = nil
                requesting = nil
            }
            if ours.contains(to) { remoteMaster = nil } else { remoteMaster = device }
            return
        }
        // A plain master: if we were handing over to it, the dance is over; if not, two masters — we yield.
        if localMaster != nil { giveUp() }
        remoteMaster = device
        if yieldedFrom?.from != device { yieldedFrom = nil }
    }

    /// The remote master agreed: report master without waiting to see our player in its _M~h~_.
    public mutating func takeOver(_ deck: Int) {
        guard yieldedFrom?.deck == deck else { return }
        if localMaster != nil && localMaster != deck { giveUp() }
        localMaster = deck
        remoteMaster = nil
        yieldedFrom = nil
    }

    /// We handed the role to `device` and never saw it assert itself (its status didn't reach us): it's master now.
    public mutating func handedOver(to device: Int) {
        guard yieldingTo == device else { return }
        giveUp()
        remoteMaster = device
    }

    /// Our master stops being master (no handoff partner): bump _Sync~n~_ like a player that gives up the role.
    public mutating func giveUp() {
        guard localMaster != nil else { return }
        localMaster = nil
        yieldingTo = nil
        syncNumber = max(largestSeen, syncNumber) + 1
    }

    /// Unsolicited handoff: our stopped master hands the role to a synced, playing device.
    public mutating func offer(to device: Int) {
        guard localMaster != nil, localMaster != device, yieldingTo == nil else { return }
        yieldingTo = device
    }

    /// A device left the network.
    public mutating func forget(_ device: Int) {
        if remoteMaster == device { remoteMaster = nil }
        if yieldingTo == device { yieldingTo = nil }
        if requesting?.from == device { requesting = nil }
        if yieldedFrom?.from == device { yieldedFrom = nil }
    }
}
