import Foundation
import simd

/// How a follow effect places its beams around the marker.
public enum FollowMode: String, Codable, CaseIterable, Sendable {
    /// Every beam on the point.
    case follow = "Seguir"
    /// Beams land on a ring around the point, each on its own side, leaving the point dark.
    case avoid = "Evitar"
    /// Beams spread evenly around the point like petals, in selection order.
    case flower = "Flor"
}

/// Like a phaser, but for aiming: a set of heads that follow a marker in some way.
/// Several can run at once (one per group, per marker…); a later one wins for a head in both.
public struct FollowEffect: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    /// Order matters for the flower (petal order).
    public var fixtureIDs: [UUID]
    public var marker: UUID
    public var mode: FollowMode
    /// Ring radius in meters (avoid, flower).
    public var radius = 2.0
    /// 0 = closed on the point, 1 = fully open at `radius`.
    public var opening = 1.0
    /// Turns the ring, in degrees.
    public var rotation = 0.0
    /// Turns per second (negative = the other way).
    public var spin = 0.0
    /// Aim each subfixture on its own (petals per cell of a bar with per-cell tilt).
    public var perCell = false
    public var running = true

    public init(name: String, fixtureIDs: [UUID], marker: UUID, mode: FollowMode) {
        self.name = name
        self.fixtureIDs = fixtureIDs
        self.marker = marker
        self.mode = mode
    }

    /// Length used to lay subfixtures along a bar (same as the 3D view).
    public static let barLength = 0.9

    /// Where member `index` of `count` aims. `from` is where that beam starts (for avoid).
    public func target(center: Vec3, from: Vec3, index: Int, count: Int, time: Double) -> Vec3 {
        let r = radius * min(max(opening, 0), 1)
        guard mode != .follow, r > 1e-4 else { return center }
        let turn = (rotation / 360 + spin * time) * 2 * .pi
        var angle: Double
        switch mode {
        case .follow:
            return center
        case .avoid:
            // Towards the head itself, so its beam stops short of the point.
            let dx = from.x - center.x, dz = from.z - center.z
            angle = hypot(dx, dz) > 1e-4 ? atan2(dz, dx) : 2 * .pi * Double(index) / Double(max(count, 1))
            angle += turn
        case .flower:
            angle = turn + 2 * .pi * Double(index) / Double(max(count, 1))
        }
        return Vec3(center.x + r * cos(angle), center.y, center.z + r * sin(angle))
    }

    /// Aims the effect's heads (and cells, with `perCell`) in `output`.
    static func apply(_ effects: [FollowEffect], to output: inout [Fixture], markers: [UUID: Vec3], time: Double,
                      previous: [UUID: FixtureState]) {
        var index: [UUID: Int] = [:]
        for (i, f) in output.enumerated() { index[f.id] = i }
        for effect in effects where effect.running {
            guard let center = markers[effect.marker] else { continue }
            var members: [(i: Int, cell: Int?)] = []
            for id in effect.fixtureIDs {
                guard let i = index[id], output[i].profile.isMovingHead else { continue }
                let f = output[i]
                let cells = f.mode.cellCount
                let perCellAim = f.mode.cellKinds.contains(.tilt) || f.mode.cellKinds.contains(.pan)
                if effect.perCell, cells > 1, perCellAim {
                    members += (1...cells).map { (i, $0) }
                } else {
                    members.append((i, nil))
                }
            }
            for (n, m) in members.enumerated() {
                var f = output[m.i]
                if let previous = previous[f.id] {
                    f.state.pan = previous.pan
                    f.state.tilt = previous.tilt
                }
                if let cell = m.cell {
                    // A cell aims like a small head at its spot along the bar.
                    let local = f.cellLocalPoints(barLength: Self.barLength)[cell - 1]
                    var head = f
                    let p = f.position.simd + Spatial.orientation(f.rotation).act(local)
                    head.position = Vec3(p.x, p.y, p.z)
                    head.state.pan = previous[f.id]?.cells[cell]?.pan ?? f.state.pan
                    head.state.tilt = previous[f.id]?.cells[cell]?.tilt ?? f.state.tilt
                    let point = effect.target(center: center, from: head.position, index: n, count: members.count, time: time)
                    guard let angles = Spatial.aim(head, at: point) else { continue }
                    var values = output[m.i].state.cells[cell] ?? CellValues()
                    if f.mode.cellKinds.contains(.tilt) { values.tilt = angles.tilt }
                    if f.mode.cellKinds.contains(.pan) { values.pan = angles.pan }
                    output[m.i].state.cells[cell] = values
                    // Whole-fixture pan (a bar that pans as one) points at the ring's center.
                    if !f.mode.cellKinds.contains(.pan), let whole = Spatial.aim(f, at: center) {
                        output[m.i].state.pan = whole.pan
                    }
                } else {
                    let point = effect.target(center: center, from: f.position, index: n, count: members.count, time: time)
                    guard let angles = Spatial.aim(f, at: point) else { continue }
                    output[m.i].state.pan = angles.pan
                    output[m.i].state.tilt = angles.tilt
                }
            }
        }
    }
}
