import Foundation

/// Semantic role of a DMX channel. Channels with the same kind share one value in the fixture state.
public enum ChannelKind: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
    case intensity
    case red, green, blue, white, amber, uv, cyan, magenta, yellow, lime
    /// Cool / warm white emitters outside the fixture's dimmer (e.g. strobe cells around an RGBW lens):
    /// the output scales them by the head's or cell's intensity and the master.
    case coolWhite, warmWhite
    case pan, tilt
    case zoom, focus, iris
    case shutter, colorWheel, gobo, prism, speed, control
    case generic

    /// Kinds driven by continuous state values (sliders), as opposed to raw per-channel DMX values.
    public var isContinuous: Bool {
        switch self {
        case .intensity, .red, .green, .blue, .white, .amber, .uv, .cyan, .magenta, .yellow, .lime,
             .coolWhite, .warmWhite, .pan, .tilt, .zoom, .focus, .iris:
            return true
        default:
            return false
        }
    }

    public var isColor: Bool {
        switch self {
        case .red, .green, .blue, .white, .amber, .uv, .cyan, .magenta, .yellow, .lime, .coolWhite, .warmWhite: return true
        default: return false
        }
    }

    public var label: String {
        switch self {
        case .intensity: "Intensidad"
        case .red: "Rojo"
        case .green: "Verde"
        case .blue: "Azul"
        case .white: "Blanco"
        case .amber: "Ámbar"
        case .uv: "UV"
        case .cyan: "Cian"
        case .magenta: "Magenta"
        case .yellow: "Amarillo"
        case .lime: "Lima"
        case .coolWhite: "Blanco frío"
        case .warmWhite: "Blanco cálido"
        case .pan: "Pan"
        case .tilt: "Tilt"
        case .zoom: "Zoom"
        case .focus: "Foco"
        case .iris: "Iris"
        case .shutter: "Shutter"
        case .colorWheel: "Rueda de color"
        case .gobo: "Gobo"
        case .prism: "Prisma"
        case .speed: "Velocidad"
        case .control: "Control"
        case .generic: "Genérico"
        }
    }
}

/// A labelled DMX range inside a channel (e.g. "Gobo 3", "Strobe slow→fast").
public struct ChannelRange: Codable, Hashable, Sendable {
    public var start: Int
    public var end: Int
    public var label: String
    /// Color of a color wheel slot ("#RRGGBB"), from the GDTF wheel. Older shows don't have it.
    public var color: String?

    /// Color to show for the slot: named in the label ("Deep red", "CTO") wins, since some GDTFs carry odd CIE
    /// values; otherwise the wheel's own color. Split positions ("red/yellow") have none.
    public var displayColor: RGB? {
        guard !label.contains("/") else { return nil }
        return ColorSwatch.guess(label) ?? color.flatMap(RGB.init(hex:))
    }

    public init(start: Int, end: Int, label: String, color: String? = nil) {
        self.start = start
        self.end = end
        self.label = label
        self.color = color
    }
}

public struct ChannelDefinition: Codable, Hashable, Sendable {
    public var name: String
    public var kind: ChannelKind
    /// 0 = coarse byte, 1 = fine byte (16-bit), 2 = ultra fine (24-bit).
    public var fineLevel: Int
    /// Coarse DMX value (0…255) used when nothing overrides the channel.
    public var defaultValue: Int
    public var ranges: [ChannelRange]
    /// Subfixture (cell / pixel / head, 1-based) this channel belongs to. 0 = explicitly the whole fixture;
    /// nil = not said, and `FixtureMode.cells` works it out from repeated functions.
    public var cell: Int?

    public init(name: String, kind: ChannelKind, fineLevel: Int = 0, defaultValue: Int = 0, ranges: [ChannelRange] = []) {
        self.name = name
        self.kind = kind
        self.fineLevel = fineLevel
        self.defaultValue = defaultValue
        self.ranges = ranges
    }
}

public struct FixtureMode: Codable, Hashable, Sendable {
    public var name: String
    public var channels: [ChannelDefinition] {
        didSet { layout = CellLayout(channels) }
    }
    /// Cells worked out once per channel list: the engine asks for them for every fixture, every frame.
    private var layout: CellLayout

    public init(name: String, channels: [ChannelDefinition]) {
        self.name = name
        self.channels = channels
        layout = CellLayout(channels)
    }

    private enum CodingKeys: String, CodingKey { case name, channels }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try c.decode(String.self, forKey: .name),
                  channels: try c.decode([ChannelDefinition].self, forKey: .channels))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(channels, forKey: .channels)
    }

    public static func == (a: FixtureMode, b: FixtureMode) -> Bool {
        a.name == b.name && a.channels == b.channels
    }

    public func hash(into h: inout Hasher) {
        h.combine(name)
        h.combine(channels)
    }

    public func has(_ kind: ChannelKind) -> Bool {
        channels.contains { $0.kind == kind }
    }

    /// Cell of each channel (nil = whole fixture). Explicit cells win; otherwise a function that repeats
    /// (12 tilts, 12 reds…) gives one cell per repetition, in order. Fine bytes follow their coarse channel.
    public var cells: [Int?] { layout.cells }

    /// Number of subfixtures (0 = none).
    public var cellCount: Int { layout.count }

    /// Functions controlled per cell.
    public var cellKinds: Set<ChannelKind> { layout.kinds }
    package var hasMasterDimmer: Bool { layout.hasMasterDimmer }
    var hasCellDimmer: Bool { layout.hasCellDimmer }
}

private struct CellLayout: Sendable {
    let cells: [Int?]
    let count: Int
    let kinds: Set<ChannelKind>
    let hasMasterDimmer: Bool
    let hasCellDimmer: Bool

    init(_ channels: [ChannelDefinition]) {
        var totals: [ChannelKind: Int] = [:]
        for c in channels where c.fineLevel == 0 && c.kind != .generic && c.cell == nil { totals[c.kind, default: 0] += 1 }
        var seen: [ChannelKind: Int] = [:]
        var lastCell: [ChannelKind: Int?] = [:]
        let cells: [Int?] = channels.map { c in
            if let explicit = c.cell {
                let cell: Int? = explicit > 0 ? explicit : nil
                lastCell[c.kind] = cell
                return cell
            }
            if c.fineLevel > 0 { return lastCell[c.kind] ?? nil }
            guard (totals[c.kind] ?? 0) > 1 else { lastCell[c.kind] = .some(nil); return nil }
            let n = (seen[c.kind] ?? 0) + 1
            seen[c.kind] = n
            lastCell[c.kind] = n
            return n
        }
        self.cells = cells
        hasMasterDimmer = zip(channels, cells).contains { $0.kind == .intensity && $1 == nil }
        hasCellDimmer = zip(channels, cells).contains { $0.kind == .intensity && $1 != nil }
        count = cells.compactMap { $0 }.max() ?? 0
        kinds = Set(zip(channels, cells).compactMap { $1 == nil ? nil : $0.kind })
    }
}

public struct FixtureProfile: Codable, Hashable, Identifiable, Sendable {
    public var manufacturer: String
    public var name: String
    /// Total pan travel in degrees (0 if the fixture can't pan).
    public var panRange: Double
    /// Total tilt travel in degrees (0 if the fixture can't tilt).
    public var tiltRange: Double
    /// Beam angle in degrees at the narrowest and widest zoom.
    public var beamAngleMin: Double
    public var beamAngleMax: Double
    public var modes: [FixtureMode]

    public var id: String { "\(manufacturer)/\(name)" }

    public var isMovingHead: Bool { panRange > 0 || tiltRange > 0 }

    public init(manufacturer: String, name: String, panRange: Double = 0, tiltRange: Double = 0,
                beamAngleMin: Double = 25, beamAngleMax: Double = 25, modes: [FixtureMode]) {
        self.manufacturer = manufacturer
        self.name = name
        self.panRange = panRange
        self.tiltRange = tiltRange
        self.beamAngleMin = beamAngleMin
        self.beamAngleMax = beamAngleMax
        self.modes = modes
    }
}
