import Foundation

/// Addresses sent by the R3NE Bands plugin (AU/VST3 in Ableton Live): one float per datagram,
/// /Band1…/Band7, /Level and /Kick under an editable template (default "/{name}/value").
public enum R3NEBandsOSC {
    /// Slots: 0…6 = Band1…Band7 (Sub, Bass, LowMid, Mid, HiMid, Presence, Air), 7 = Level, 8 = Kick.
    public static let slotCount = 9
    public static let levelSlot = 7
    public static let kickSlot = 8

    /// Slot for an address, or nil when it isn't a band (so /foton/... never matches).
    /// Accepts the default template and variants: /x/Band3, /bands/Level, /KICK…
    public static func slot(for address: String) -> Int? {
        let parts = address.split(separator: "/")
        // Foton's own commands (/foton/executor/1/level…) are never bands.
        if parts.first?.lowercased() == "foton" { return nil }
        for part in parts {
            let p = part.lowercased()
            if p.hasPrefix("band"), let n = Int(p.dropFirst(4)), (1...7).contains(n) { return n - 1 }
            if p == "level" { return levelSlot }
            if p == "kick" { return kickSlot }
        }
        return nil
    }

    /// Seven bands to Foton's three: the loudest of each range (each plugin band is already normalized,
    /// and an average would flatten the hits).
    public static func bands(from v: [Float]) -> AudioBands {
        guard v.count >= 8 else { return AudioBands() }
        return AudioBands(low: Double(max(v[0], v[1])),
                          mid: Double(max(v[2], v[3])),
                          high: Double(max(v[4], v[5], v[6])),
                          level: Double(v[7]))
    }
}

/// Latest values from R3NE Bands. Written on the OSC queue (hundreds of packets a second, never
/// through the main thread), read once per engine frame. Silence after `timeout` without packets.
public final class OSCBandsInput: @unchecked Sendable {
    public static let timeout = 0.5

    private let lock = NSLock()
    private var values = [Float](repeating: 0, count: R3NEBandsOSC.slotCount)
    private var lastPacket = -Double.infinity
    private var kickHigh = false
    private var kickPending = false

    public init() {}

    public static func clock() -> Double { ProcessInfo.processInfo.systemUptime }

    /// Stores a value. A kick rising past 0.5 is latched until the next read, so a short pulse
    /// between two engine frames is never lost.
    public func set(_ slot: Int, _ value: Float, now: Double = clock()) {
        guard (0..<R3NEBandsOSC.slotCount).contains(slot) else { return }
        let v = min(max(value.isFinite ? value : 0, 0), 1)
        lock.lock()
        defer { lock.unlock() }
        values[slot] = v
        lastPacket = now
        if slot == R3NEBandsOSC.kickSlot {
            if v > 0.5, !kickHigh { kickPending = true }
            kickHigh = v > 0.5
        }
    }

    /// Bands to use now, and whether a kick started since the last read.
    public func read(now: Double = clock()) -> (bands: AudioBands, kick: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard now - lastPacket < Self.timeout else {
            kickHigh = false
            kickPending = false
            return (AudioBands(), false)
        }
        let kick = kickPending
        kickPending = false
        return (R3NEBandsOSC.bands(from: values), kick)
    }

    /// Seconds since the last packet (nil if none yet).
    public func age(now: Double = clock()) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return lastPacket.isFinite ? now - lastPacket : nil
    }
}
