import Foundation

/// Turns fixture states into raw DMX universes.
public enum DMXRenderer {
    public static let universeSize = 512

    /// Returns one 512-byte frame per universe in use, keyed by 1-based universe number.
    public static func render(_ fixtures: [Fixture], grandMaster: Double = 1, blackout: Bool = false) -> [Int: [UInt8]] {
        var frames: [Int: [UInt8]] = [:]
        let master = blackout ? 0 : grandMaster
        for fixture in fixtures {
            // Mutate the dictionary value in place. Copying a universe out for each
            // fixture forces a 512-byte copy on the first channel write.
            if fixture.isPatched {
                write(fixture, address: fixture.address,
                      into: &frames[fixture.universe, default: .init(repeating: 0, count: universeSize)],
                      master: master)
            }
            for target in fixture.extraPatches where target.universe >= 1 && target.address >= 1 {
                write(fixture, address: target.address,
                      into: &frames[target.universe, default: .init(repeating: 0, count: universeSize)],
                      master: master)
            }
        }
        return frames
    }

    public static func write(_ fixture: Fixture, into frame: inout [UInt8], master: Double) {
        write(fixture, address: fixture.address, into: &frame, master: master)
    }

    private static func write(_ fixture: Fixture, address: Int, into frame: inout [UInt8], master: Double) {
        let mode = fixture.mode
        let state = fixture.state
        let profile = fixture.profile
        let cells = mode.cells
        let hasCells = mode.cellCount > 0
        // A dimmer channel for the whole fixture (a master) next to per-cell dimmers.
        let hasMasterDimmer = mode.hasMasterDimmer
        // Fixtures without a dimmer get a virtual one: their color channels are scaled by intensity.
        let virtualDimmer = !hasMasterDimmer && !mode.hasCellDimmer
        // Cells without their own dimmer channel: a cell level (from a phaser or pattern) scales their colors.
        let cellsHaveDimmer = mode.hasCellDimmer
        let level = min(max(master, 0), 1)
        let dimmer = state[.intensity] * level

        func cellIntensity(_ n: Int) -> Double {
            if let v = state.cells[n]?.values[.intensity] {
                // With a master dimmer the cell is a share of it; without one, it's the cell's own level.
                return hasMasterDimmer ? v : v * level
            }
            return hasMasterDimmer ? 1 : dimmer
        }

        for (offset, channel) in mode.channels.enumerated() {
            let index = address - 1 + offset
            guard index >= 0, index < universeSize else { continue }
            let cell = hasCells ? cells[offset] : nil
            let cellState = cell.flatMap { state.cells[$0] }

            let normalized: Double?
            switch channel.kind {
            case .intensity:
                normalized = cell.map(cellIntensity) ?? dimmer
            case .pan:
                let logical = cellState?.pan ?? state.pan
                let model = fixture.invertPan ? -logical : logical
                let physical = fixture.outputAngles(physicalPan: model, physicalTilt: 0).pan
                normalized = profile.panRange > 0 ? (physical + profile.panRange / 2) / profile.panRange : 0.5
            case .tilt:
                let logical = cellState?.tilt ?? state.tilt
                let model = fixture.invertTilt ? -logical : logical
                let physical = fixture.outputAngles(physicalPan: 0, physicalTilt: model).tilt
                normalized = profile.tiltRange > 0 ? (physical + profile.tiltRange / 2) / profile.tiltRange : 0.5
            case .coolWhite, .warmWhite:
                // Not under any dimmer channel: follow the head's / cell's intensity and the master.
                let v = state.value(channel.kind, cell: cell)
                if let cell {
                    normalized = v * (hasMasterDimmer ? dimmer * (state.cells[cell]?.values[.intensity] ?? 1) : cellIntensity(cell))
                } else {
                    normalized = v * dimmer
                }
            case let kind where kind.isColor:
                let v = state.value(kind, cell: cell)
                if virtualDimmer {
                    normalized = v * (cell.map { state.cells[$0]?.values[.intensity] ?? 1 } ?? 1) * dimmer
                } else if let cell, !cellsHaveDimmer, let share = state.cells[cell]?.values[.intensity] {
                    normalized = v * share
                } else {
                    normalized = v
                }
            case let kind where kind.isContinuous:
                normalized = state.value(kind, cell: cell)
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
        // `min`/`max` let NaN through and UInt32(NaN) traps: a non-finite value is dark.
        let clamped = value.isFinite ? min(max(value, 0), 1) : 0
        let full = UInt32((clamped * 16_777_215).rounded()) // 24-bit
        switch level {
        case 0: return UInt8(full >> 16)
        case 1: return UInt8((full >> 8) & 0xFF)
        default: return UInt8(full & 0xFF)
        }
    }
}
