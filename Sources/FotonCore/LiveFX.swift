import Foundation

/// How the chase moves through its fixtures.
public enum ChasePattern: String, CaseIterable, Sendable {
    /// One at a time, first to last.
    case forward
    /// One at a time, last to first.
    case backward
    /// First to last and back.
    case bounce
    /// Odd ones, then even ones.
    case oddEven
    /// A soft wave that travels along the order.
    case wave

    /// SF Symbol for the direction buttons.
    public var symbol: String {
        switch self {
        case .forward: "arrow.right"
        case .backward: "arrow.left"
        case .bounce: "arrow.left.and.right"
        case .oddEven: "circle.grid.2x1.left.filled"
        case .wave: "water.waves"
        }
    }

    public var title: String {
        switch self {
        case .forward: "→"
        case .backward: "←"
        case .bounce: "↔"
        case .oddEven: "Pares/impares"
        case .wave: "Ola"
        }
    }
}

/// Colors for the momentary color flash.
public enum FlashColor: String, CaseIterable, Codable, Sendable {
    case red, green, blue, amber, white, uv

    public var title: String {
        switch self {
        case .red: "Rojo"
        case .green: "Verde"
        case .blue: "Azul"
        case .amber: "Ámbar"
        case .white: "Blanco"
        case .uv: "UV"
        }
    }

    /// From a Spanish or English name (`rojo`, `red`, `uv`…).
    public init?(name: String) {
        let n = name.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        switch n {
        case "rojo", "red": self = .red
        case "verde", "green": self = .green
        case "azul", "blue": self = .blue
        case "ambar", "amber": self = .amber
        case "blanco", "white": self = .white
        case "uv", "ultravioleta", "violeta": self = .uv
        default: return nil
        }
    }

    /// RGB for fixtures without a dedicated emitter.
    public var rgb: (Double, Double, Double) {
        switch self {
        case .red: (1, 0, 0)
        case .green: (0, 1, 0)
        case .blue: (0, 0, 1)
        case .amber: (1, 0.5, 0)
        case .white: (1, 1, 1)
        case .uv: (0.35, 0, 1)
        }
    }
}

/// Momentary performance effects on top of everything else, all locked to the beat clock.
public struct LiveFX: Equatable, Sendable {
    public var strobe: BeatDivision?
    /// Fraction of each strobe step the light is on.
    public var strobeDuty = 0.35
    public var blinder = false
    public var chase: BeatDivision?
    public var chasePattern = ChasePattern.forward
    /// Order of the chase (empty = the targets, or every fixture, in patch order).
    public var chaseFixtures: [UUID] = []
    /// Intensity jumps to full on each step and decays: a kick-drum hit.
    public var pulse: BeatDivision?
    /// A random part of the fixtures lit on each step.
    public var sparkle: BeatDivision?
    /// Share of fixtures lit by the sparkle.
    public var sparkleDensity = 0.3
    /// Everything (in scope) at full in this color.
    public var colorFlash: FlashColor?
    /// Everything (in scope) dark.
    public var kill = false
    /// Fixtures the effects act on; nil = all.
    public var targets: Set<UUID>?

    public init() {}

    public var isActive: Bool {
        strobe != nil || blinder || chase != nil || pulse != nil || sparkle != nil || colorFlash != nil || kill
    }

    /// 1 while the strobe is lit, 0 while dark.
    public static func gate(beats: Double, division: BeatDivision, duty: Double) -> Double {
        let step = beats / division.beats
        return step - step.rounded(.down) < duty ? 1 : 0
    }

    /// Index of the lit fixture in a chase of `count` fixtures.
    public static func chaseStep(beats: Double, division: BeatDivision, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let step = Int((beats / division.beats).rounded(.down))
        return ((step % count) + count) % count
    }

    /// Intensity of fixture `index` of `count` in a chase.
    public static func chaseLevel(_ pattern: ChasePattern, beats: Double, division: BeatDivision, index: Int, count: Int) -> Double {
        guard count > 0 else { return 0 }
        let position = beats / division.beats
        let step = Int(position.rounded(.down))
        switch pattern {
        case .forward:
            return chaseStep(beats: beats, division: division, count: count) == index ? 1 : 0
        case .backward:
            return chaseStep(beats: beats, division: division, count: count) == count - 1 - index ? 1 : 0
        case .bounce:
            guard count > 1 else { return 1 }
            let period = 2 * (count - 1)
            let s = ((step % period) + period) % period
            return (s < count ? s : period - s) == index ? 1 : 0
        case .oddEven:
            return (step & 1) == (index & 1) ? 1 : 0
        case .wave:
            // The crest moves one fixture per step; each light fades over about a fixture and a half.
            let crest = position.truncatingRemainder(dividingBy: Double(count))
            var d = abs(crest - Double(index))
            d = min(d, Double(count) - d)
            return max(0, 1 - d / 1.5)
        }
    }

    /// 1 at the start of each step, falling to 0 by its end.
    public static func pulseLevel(beats: Double, division: BeatDivision) -> Double {
        let step = beats / division.beats
        let x = step - step.rounded(.down)
        return (1 - x) * (1 - x)
    }

    /// Whether fixture `index` is lit by the sparkle in the current step (the same fixtures for the whole step).
    public static func sparkleLit(beats: Double, division: BeatDivision, index: Int, density: Double) -> Bool {
        let step = UInt64(bitPattern: Int64((beats / division.beats).rounded(.down)))
        var h = step &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(index) &* 0xBF58_476D_1CE4_E5B9
        h ^= h >> 31
        h = h &* 0x94D0_49BB_1331_11EB
        h ^= h >> 29
        return Double(h % 10_000) / 10_000 < density
    }

    /// - Parameter blind: the full-white look of a fixture, for the blinder and the color flash.
    public func apply(to fixtures: inout [Fixture], beats: Double, blind: (Fixture) -> FixtureState) {
        let inScope = fixtures.indices.filter { targets?.contains(fixtures[$0].id) ?? true }
        guard !inScope.isEmpty else { return }
        if let chase {
            let order = chaseFixtures.isEmpty ? inScope.map { fixtures[$0].id } : chaseFixtures
            let position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            for i in inScope {
                guard let n = position[fixtures[i].id] else { continue }
                fixtures[i].state[.intensity] = Self.chaseLevel(chasePattern, beats: beats, division: chase, index: n, count: order.count)
            }
        }
        if let sparkle {
            for (n, i) in inScope.enumerated() {
                let lit = Self.sparkleLit(beats: beats, division: sparkle, index: n, density: sparkleDensity)
                fixtures[i].state[.intensity] = lit ? 1 : 0
            }
        }
        if let pulse {
            let level = Self.pulseLevel(beats: beats, division: pulse)
            for i in inScope { fixtures[i].state[.intensity] *= level }
        }
        if blinder {
            for i in inScope { fixtures[i].state = blind(fixtures[i]) }
        }
        if let colorFlash {
            for i in inScope {
                let intensity = fixtures[i].state[.intensity]
                fixtures[i].state = Self.colored(fixtures[i], blind(fixtures[i]), colorFlash)
                // Over a chase or a pulse the color follows their intensity; alone it is at full.
                if chase != nil || sparkle != nil || pulse != nil { fixtures[i].state[.intensity] = intensity }
            }
        }
        if let strobe {
            let g = Self.gate(beats: beats, division: strobe, duty: strobeDuty)
            for i in inScope { fixtures[i].state[.intensity] *= g }
        }
        if kill {
            for i in inScope {
                fixtures[i].state[.intensity] = 0
                for n in fixtures[i].state.cells.keys where fixtures[i].state.cells[n]?.values[.intensity] != nil {
                    fixtures[i].state.cells[n]?.values[.intensity] = 0
                }
            }
        }
    }

    /// `state` in `color`, on the whole fixture and on every cell that has its own color or intensity.
    static func colored(_ f: Fixture, _ state: FixtureState, _ color: FlashColor) -> FixtureState {
        var s = state
        func paint(_ values: inout [ChannelKind: Double], has: (ChannelKind) -> Bool) {
            for kind in [ChannelKind.amber, .uv, .lime, .white] where has(kind) { values[kind] = 0 }
            if has(.cyan) {
                let (r, g, b) = color.rgb
                values[.cyan] = 1 - r
                values[.magenta] = 1 - g
                values[.yellow] = 1 - b
            }
            switch color {
            case .uv where has(.uv):
                values[.red] = 0; values[.green] = 0; values[.blue] = 0
                values[.uv] = 1
            case .amber where has(.amber):
                values[.red] = 0; values[.green] = 0; values[.blue] = 0
                values[.amber] = 1
            case .white where has(.white):
                values[.red] = 1; values[.green] = 1; values[.blue] = 1
                values[.white] = 1
            default:
                let (r, g, b) = color.rgb
                values[.red] = r; values[.green] = g; values[.blue] = b
            }
        }
        paint(&s.values) { f.mode.has($0) }
        let cellKinds = f.mode.cellKinds
        if f.mode.cellCount > 0, cellKinds.contains(where: { [.red, .cyan, .intensity].contains($0) }) {
            for n in 1...f.mode.cellCount {
                var cell = s.cells[n] ?? CellValues()
                paint(&cell.values) { cellKinds.contains($0) }
                if cellKinds.contains(.intensity) { cell.values[.intensity] = 1 }
                s.cells[n] = cell
            }
        }
        return s
    }

    /// Strobe speed for a build-up: none in the first half, then 1/4 → 1/8 → 1/16 → 1/32 towards the drop.
    public static func buildUpDivision(progress: Double) -> BeatDivision? {
        switch progress {
        case ..<0.5: nil
        case ..<0.75: .quarter
        case ..<0.875: .eighth
        case ..<0.96: .sixteenth
        default: .thirtySecond
        }
    }
}
