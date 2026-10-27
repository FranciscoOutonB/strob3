import Foundation

/// Turns fixture states into raw DMX universes.
public enum DMXRenderer {
    public static let universeSize = 512

    /// Returns one 512-byte frame per universe in use, keyed by 1-based universe number.
    public static func render(_ fixtures: [Fixture], grandMaster: Double = 1, blackout: Bool = false) -> [Int: [UInt8]] {
        var frames: [Int: [UInt8]] = [:]
        for fixture in fixtures {
            var frame = frames[fixture.universe] ?? [UInt8](repeating: 0, count: universeSize)
            write(fixture, into: &frame, master: blackout ? 0 : grandMaster)
            frames[fixture.universe] = frame
        }
        return frames
    }

    public static func write(_ fixture: Fixture, into frame: inout [UInt8], master: Double) {
        let mode = fixture.mode
        let state = fixture.state
        let profile = fixture.profile
        // Fixtures without a dimmer get a virtual one: their color channels are scaled by intensity.
        let virtualDimmer = !mode.has(.intensity)
        let dimmer = state[.intensity] * min(max(master, 0), 1)

        for (offset, channel) in mode.channels.enumerated() {
            let index = fixture.address - 1 + offset
            guard index >= 0, index < universeSize else { continue }

            let normalized: Double?
            switch channel.kind {
            case .intensity:
                normalized = dimmer
            case .pan:
                let n = profile.panRange > 0 ? (state.pan + profile.panRange / 2) / profile.panRange : 0.5
                normalized = fixture.invertPan ? 1 - n : n
            case .tilt:
                let n = profile.tiltRange > 0 ? (state.tilt + profile.tiltRange / 2) / profile.tiltRange : 0.5
                normalized = fixture.invertTilt ? 1 - n : n
            case let kind where kind.isColor:
                let v = state[kind]
                normalized = virtualDimmer ? v * dimmer : v
            case let kind where kind.isContinuous:
                normalized = state[kind]
            default:
                normalized = nil
            }

            if let normalized {
                frame[index] = byte(of: normalized, level: channel.fineLevel)
            } else if channel.fineLevel == 0 {
                frame[index] = UInt8(clamping: state.raw[channel.name] ?? channel.defaultValue)
            } else {
                frame[index] = 0
            }
        }
    }

    /// Splits a 0…1 value into coarse (level 0), fine (level 1) or ultra-fine (level 2) bytes.
    static func byte(of value: Double, level: Int) -> UInt8 {
        let clamped = min(max(value, 0), 1)
        let full = UInt32((clamped * 16_777_215).rounded()) // 24-bit
        switch level {
        case 0: return UInt8(full >> 16)
        case 1: return UInt8((full >> 8) & 0xFF)
        default: return UInt8(full & 0xFF)
        }
    }
}
