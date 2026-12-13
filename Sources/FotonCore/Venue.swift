import Foundation
import simd

/// What a zone of the venue is, for drawing and labels.
public enum VenueAreaKind: String, Codable, CaseIterable, Sendable {
    case stage, audience, booth, bar, structure, other

    public var label: String {
        switch self {
        case .stage: "Escenario"
        case .audience: "Público / pista"
        case .booth: "Cabina / FOH"
        case .bar: "Barra"
        case .structure: "Estructura / truss"
        case .other: "Otro"
        }
    }

    /// Display color (RGB 0…1).
    public var rgb: (Double, Double, Double) {
        switch self {
        case .stage: (0.55, 0.55, 0.6)
        case .audience: (0.25, 0.45, 0.85)
        case .booth: (0.9, 0.6, 0.2)
        case .bar: (0.7, 0.35, 0.7)
        case .structure: (0.85, 0.85, 0.85)
        case .other: (0.4, 0.7, 0.5)
        }
    }
}

/// A zone of the venue on the floor plan: rectangle or ellipse, possibly raised (a stage deck) or hung (a truss).
public struct VenueArea: Codable, Hashable, Identifiable, Sendable {
    public enum Shape: String, Codable, CaseIterable, Sendable { case rectangle, ellipse }

    public var id = UUID()
    public var name: String
    public var kind: VenueAreaKind
    public var shape: Shape = .rectangle
    /// Centre on the floor (x, z) in meters.
    public var x: Double
    public var z: Double
    public var width: Double
    public var depth: Double
    /// Turn around the vertical axis, degrees.
    public var rotation = 0.0
    /// Height of its top above the floor: a stage deck, a riser, a truss.
    public var elevation = 0.0

    public init(name: String, kind: VenueAreaKind, shape: Shape = .rectangle, x: Double, z: Double,
                width: Double, depth: Double, rotation: Double = 0, elevation: Double = 0) {
        self.name = name
        self.kind = kind
        self.shape = shape
        self.x = x
        self.z = z
        self.width = width
        self.depth = depth
        self.rotation = rotation
        self.elevation = elevation
    }
}

/// A 3D model of the room or set (OBJ, USDZ, DAE, SCN) placed in the venue.
public struct VenueModel: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    /// File on disk (models aren't copied into the show).
    public var path: String
    public var position = Vec3.zero
    /// Degrees (pitch, yaw, roll).
    public var rotation = Vec3.zero
    /// Model units → meters (0.001 for models drawn in millimetres, 0.01 for centimetres).
    public var scale = 1.0

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

/// The whole room, not just the stage: its size and its zones. The origin is the venue's reference point
/// (by default the centre of the main stage); X right, Z towards the audience, Y up.
public struct Venue: Codable, Hashable, Sendable {
    public var name = "Venue"
    public var width: Double
    public var depth: Double
    /// Ceiling or rigging height.
    public var height: Double
    /// Centre of the room relative to the origin.
    public var centerX = 0.0
    public var centerZ = 0.0
    public var areas: [VenueArea]
    /// 3D models of the room, stage set, trusses…
    public var models: [VenueModel] = []

    public init(name: String = "Venue", width: Double, depth: Double, height: Double, centerX: Double = 0,
                centerZ: Double = 0, areas: [VenueArea]) {
        self.name = name
        self.width = width
        self.depth = depth
        self.height = height
        self.centerX = centerX
        self.centerZ = centerZ
        self.areas = areas
    }

    private enum CodingKeys: String, CodingKey { case name, width, depth, height, centerX, centerZ, areas, models }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Venue"
        width = try c.decode(Double.self, forKey: .width)
        depth = try c.decode(Double.self, forKey: .depth)
        height = try c.decodeIfPresent(Double.self, forKey: .height) ?? 8
        centerX = try c.decodeIfPresent(Double.self, forKey: .centerX) ?? 0
        centerZ = try c.decodeIfPresent(Double.self, forKey: .centerZ) ?? 0
        areas = try c.decodeIfPresent([VenueArea].self, forKey: .areas) ?? []
        models = try c.decodeIfPresent([VenueModel].self, forKey: .models) ?? []
    }

    /// The venue shows had before venues existed: a stage at the origin and the room around it.
    public static func around(stageWidth: Double, stageDepth: Double) -> Venue {
        let width = max(stageWidth + 16, 24), depth = max(stageDepth * 3, 24)
        let roomFront = -stageDepth / 2 - 2 + depth
        return Venue(width: width, depth: depth, height: 8, centerX: 0, centerZ: -stageDepth / 2 - 2 + depth / 2, areas: [
            VenueArea(name: "Escenario", kind: .stage, x: 0, z: 0, width: stageWidth, depth: stageDepth, elevation: 0),
            VenueArea(name: "Público", kind: .audience, x: 0, z: (stageDepth / 2 + roomFront - 4) / 2 + 0.5,
                      width: width - 4, depth: max(roomFront - 4 - stageDepth / 2 - 1, 2)),
            VenueArea(name: "FOH", kind: .booth, x: 0, z: roomFront - 3, width: 4, depth: 2.5, elevation: 0.3),
        ])
    }

    /// Ready-made rooms to start from.
    public static let templates: [(name: String, venue: Venue)] = [
        ("Club (escenario frontal)", around(stageWidth: 8, stageDepth: 5)),
        ("Teatro", Venue(name: "Teatro", width: 26, depth: 34, height: 12, centerZ: 10, areas: [
            VenueArea(name: "Escenario", kind: .stage, x: 0, z: 0, width: 14, depth: 10, elevation: 1),
            VenueArea(name: "Platea", kind: .audience, x: 0, z: 15, width: 22, depth: 16),
            VenueArea(name: "Truss frontal", kind: .structure, x: 0, z: 5.5, width: 12, depth: 0.3, elevation: 7),
            VenueArea(name: "FOH", kind: .booth, x: 0, z: 24, width: 4, depth: 2.5),
        ])),
        ("Rave 360° (cabina al centro)", Venue(name: "Rave 360", width: 40, depth: 40, height: 10, areas: [
            VenueArea(name: "Pista", kind: .audience, shape: .ellipse, x: 0, z: 0, width: 34, depth: 34),
            VenueArea(name: "Cabina DJ", kind: .booth, shape: .ellipse, x: 0, z: 0, width: 5, depth: 5, elevation: 1),
            VenueArea(name: "Truss circular", kind: .structure, shape: .ellipse, x: 0, z: 0, width: 16, depth: 16, elevation: 7),
        ])),
        ("Festival (escenario + pista grande)", Venue(name: "Festival", width: 60, depth: 70, height: 16, centerZ: 28, areas: [
            VenueArea(name: "Escenario", kind: .stage, x: 0, z: 0, width: 20, depth: 14, elevation: 1.8),
            VenueArea(name: "Pista", kind: .audience, x: 0, z: 34, width: 54, depth: 46),
            VenueArea(name: "Torre FOH", kind: .booth, x: 0, z: 40, width: 6, depth: 4, elevation: 1),
            VenueArea(name: "Barra", kind: .bar, x: -22, z: 50, width: 10, depth: 3),
        ])),
    ]

    /// Main stage (first stage zone), for older code that wants a stage size.
    public var stage: VenueArea? { areas.first { $0.kind == .stage } }

    /// Room bounds (minX, minZ, maxX, maxZ).
    public var bounds: (minX: Double, minZ: Double, maxX: Double, maxZ: Double) {
        (centerX - width / 2, centerZ - depth / 2, centerX + width / 2, centerZ + depth / 2)
    }
}

// MARK: - Arrays

/// How fixtures are laid out together.
public enum ArrayShape: String, Codable, CaseIterable, Sendable {
    case circle, arc, line, grid

    public var label: String {
        switch self {
        case .circle: "Círculo"
        case .arc: "Arco"
        case .line: "Línea"
        case .grid: "Grilla"
        }
    }
}

/// Which way each fixture's front (local +Z, the side a pixel bar faces) points in a circle or arc.
public enum ArrayFacing: String, Codable, CaseIterable, Sendable {
    /// Front away from the centre; a bar lies along the circle.
    case outward
    /// Front towards the centre; a bar lies along the circle.
    case inward
    /// A bar lies along the radius, like spokes.
    case radial
    /// Every fixture turned the same way.
    case fixed

    public var label: String {
        switch self {
        case .outward: "Hacia afuera"
        case .inward: "Hacia el centro"
        case .radial: "Radial (rayos)"
        case .fixed: "Todas igual"
        }
    }
}

/// Places fixtures in a circle, arc, line or grid, with their yaw.
public struct ArrayLayout: Codable, Hashable, Sendable {
    public var shape: ArrayShape = .circle
    /// Centre (x, z) and height (y).
    public var center = Vec3(0, 6, 0)
    public var radius = 6.0
    /// Where the first fixture goes, degrees clockwise seen from above, 0 = upstage.
    public var startAngle = 0.0
    /// Arc length in degrees.
    public var sweep = 180.0
    /// Distance between fixtures in lines and grids.
    public var spacing = 1.0
    public var columns = 4
    /// Direction of a line, degrees (0 = along X).
    public var lineAngle = 0.0
    public var facing: ArrayFacing = .outward
    /// Yaw for `.fixed`, lines and grids.
    public var yaw = 0.0
    /// Extra yaw added to every fixture (fine tuning).
    public var yawOffset = 0.0
    /// Clockwise (true) or counter-clockwise around the circle.
    public var clockwise = true

    public init() {}

    /// Position and yaw (degrees) for each of `count` fixtures, in order.
    public func placements(count: Int) -> [(position: Vec3, yaw: Double)] {
        guard count > 0 else { return [] }
        let y = center.y
        switch shape {
        case .circle, .arc:
            let step: Double
            if shape == .circle {
                step = 360 / Double(count)
            } else {
                step = count > 1 ? sweep / Double(count - 1) : 0
            }
            return (0..<count).map { i in
                let a = startAngle + (clockwise ? 1 : -1) * step * Double(i)
                let r = a * .pi / 180
                // a = 0 upstage (−Z), growing clockwise seen from above (towards +X).
                let position = Vec3(center.x + radius * sin(r), y, center.z - radius * cos(r))
                // Outward: the fixture's +Z (its front) points away from the centre.
                let outward = 180 - a
                let yaw: Double
                switch facing {
                case .outward: yaw = outward
                case .inward: yaw = outward + 180
                case .radial: yaw = outward + 90
                case .fixed: yaw = self.yaw
                }
                return (position, Self.normalize(yaw + yawOffset))
            }
        case .line:
            let r = lineAngle * .pi / 180
            let dir = SIMD2(cos(r), sin(r))
            return (0..<count).map { i in
                let t = (Double(i) - Double(count - 1) / 2) * spacing
                return (Vec3(center.x + dir.x * t, y, center.z + dir.y * t), Self.normalize(yaw + yawOffset))
            }
        case .grid:
            let cols = max(columns, 1), rows = (count + cols - 1) / cols
            return (0..<count).map { i in
                let c = i % cols, row = i / cols
                let x = (Double(c) - Double(cols - 1) / 2) * spacing
                let z = (Double(row) - Double(rows - 1) / 2) * spacing
                return (Vec3(center.x + x, y, center.z + z), Self.normalize(yaw + yawOffset))
            }
        }
    }

    /// Degrees in (−180, 180].
    public static func normalize(_ degrees: Double) -> Double {
        var d = degrees.truncatingRemainder(dividingBy: 360)
        if d <= -180 { d += 360 }
        if d > 180 { d -= 360 }
        return d
    }
}

extension Fixture {
    /// Direction the fixture's front faces on the floor plan (unit x, z), from its yaw.
    public var planFacing: SIMD2<Double> {
        let front = Spatial.orientation(rotation).act(SIMD3(0, 0, 1))
        let v = SIMD2(front.x, front.z)
        let length = simd_length(v)
        return length > 1e-6 ? v / length : SIMD2(0, 1)
    }

    /// Pixel bars and strips (several RGB cells) are drawn as bars on the plan.
    public var isBar: Bool { mode.channels.filter { $0.kind == .red && $0.fineLevel == 0 }.count > 1 || mode.cellCount > 1 }

    /// Where each cell sits along the bar (local X, meters), for a bar `length` long. Empty without cells.
    public func cellOffsets(length: Double) -> [Double] {
        let n = mode.cellCount
        guard n > 1 else { return [] }
        return (0..<n).map { -length / 2 + (Double($0) + 0.5) * length / Double(n) }
    }

    /// Which gobo is in (1…), or nil when the wheel is open / there's no gobo channel.
    /// Uses the channel's ranges when the profile has them ("Open", "Gobo 3"…), otherwise steps of 16.
    public var goboIndex: Int? {
        guard let channel = mode.channels.first(where: { $0.kind == .gobo && $0.fineLevel == 0 }) else { return nil }
        let value = state.raw[channel.name] ?? channel.defaultValue
        if channel.ranges.isEmpty { return value < 8 ? nil : value / 16 }
        guard let range = channel.ranges.first(where: { value >= $0.start && value <= $0.end }) else { return nil }
        let label = range.label.lowercased()
        if ["open", "abierto", "white", "blanco", "no gobo"].contains(where: label.contains) { return nil }
        let gobos = channel.ranges.filter { r in !["open", "abierto", "white", "blanco", "no gobo"].contains(where: r.label.lowercased().contains) }
        return (gobos.firstIndex(of: range) ?? 0) + 1
    }
}
