import Foundation

/// Semantic role of a DMX channel. Channels with the same kind share one value in the fixture state.
public enum ChannelKind: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
    case intensity
    case red, green, blue, white, amber, uv, cyan, magenta, yellow, lime
    case pan, tilt
    case zoom, focus, iris
    case shutter, colorWheel, gobo, prism, speed, control
    case generic

    /// Kinds driven by continuous state values (sliders), as opposed to raw per-channel DMX values.
    public var isContinuous: Bool {
        switch self {
        case .intensity, .red, .green, .blue, .white, .amber, .uv, .cyan, .magenta, .yellow, .lime,
             .pan, .tilt, .zoom, .focus, .iris:
            return true
        default:
            return false
        }
    }

    public var isColor: Bool {
        switch self {
        case .red, .green, .blue, .white, .amber, .uv, .cyan, .magenta, .yellow, .lime: return true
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

    public init(start: Int, end: Int, label: String) {
        self.start = start
        self.end = end
        self.label = label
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
    public var channels: [ChannelDefinition]

    public init(name: String, channels: [ChannelDefinition]) {
        self.name = name
        self.channels = channels
    }

    public func has(_ kind: ChannelKind) -> Bool {
        channels.contains { $0.kind == kind }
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
