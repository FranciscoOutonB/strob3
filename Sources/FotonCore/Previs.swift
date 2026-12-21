import Foundation

/// SceneKit work required since this camera's previous sync.
package struct PrevisDelta: OptionSet {
    package let rawValue: UInt8
    package init(rawValue: UInt8) { self.rawValue = rawValue }

    package static let rebuild = Self(rawValue: 1)
    package static let mount = Self(rawValue: 2)
    package static let aim = Self(rawValue: 4)
    package static let appearance = Self(rawValue: 8)
    package static let selection = Self(rawValue: 16)
    package static let all: Self = [.rebuild, .mount, .aim, .appearance, .selection]

    package static func changes(from old: Fixture?, to f: Fixture, selectionChanged: Bool,
                                lightingChanged: Bool) -> Self {
        guard let old, old.id == f.id, old.modeIndex == f.modeIndex,
              old.profile == f.profile, old.stripPath == f.stripPath else { return .all }
        var result: Self = []
        if selectionChanged { result.insert(.selection) }
        if old.position != f.position || old.rotation != f.rotation {
            result.formUnion([.mount, .aim])
        }
        let a = old.state, b = f.state
        if old.invertPan != f.invertPan || old.invertTilt != f.invertTilt ||
            a.pan != b.pan || a.tilt != b.tilt || a[.zoom] != b[.zoom] {
            result.insert(.aim)
        }
        if lightingChanged || a.values != b.values || a.raw != b.raw {
            result.insert(.appearance)
        }
        if a.cells != b.cells {
            result.insert(.appearance)
            if !f.isStrip && (a.cells.count != b.cells.count || a.cells.contains(where: { id, cell in
                guard let next = b.cells[id] else { return true }
                return cell.tilt != next.tilt || cell.pan != next.pan
            })) { result.insert(.aim) }
        }
        return result
    }
}

/// A label can conflict only with points in its own or the eight adjacent squares.
package enum PlanSpacing {
    package static func crowded(_ points: [CGPoint], below distance: Double) -> Bool {
        guard points.count > 1, distance > 0 else { return false }
        var grid: [SIMD2<Double>: [CGPoint]] = [:]
        for point in points where point.x.isFinite && point.y.isFinite {
            let key = SIMD2(floor(point.x / distance), floor(point.y / distance))
            for dx in -1...1 {
                for dy in -1...1 {
                    let neighbor = key + SIMD2(Double(dx), Double(dy))
                    guard let bucket = grid[neighbor] else { continue }
                    for other in bucket {
                        let x = point.x - other.x, y = point.y - other.y
                        if x * x + y * y < distance * distance { return true }
                    }
                }
            }
            grid[key, default: []].append(point)
        }
        return false
    }
}
