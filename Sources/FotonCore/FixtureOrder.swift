import Foundation
import simd

/// A camera to sort fixtures as they appear on screen.
public struct ViewerFrame: Hashable, Sendable {
    public var position: SIMD3<Double>
    public var right: SIMD3<Double>
    public var up: SIMD3<Double>
    /// Direction the camera looks at.
    public var forward: SIMD3<Double>

    public init(position: SIMD3<Double>, right: SIMD3<Double>, up: SIMD3<Double>, forward: SIMD3<Double>) {
        self.position = position
        self.right = simd_normalize(right)
        self.up = simd_normalize(up)
        self.forward = simd_normalize(forward)
    }

    /// Camera at `position` looking at `target`, world Y up.
    public static func looking(from position: SIMD3<Double>, at target: SIMD3<Double>) -> ViewerFrame {
        let forward = simd_normalize(target - position)
        let right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
        return ViewerFrame(position: position, right: right, up: simd_cross(right, forward), forward: forward)
    }

    /// The audience's view: from downstage looking upstage, so +X is to their right.
    public static let audience = ViewerFrame.looking(from: SIMD3(0, 1.7, 30), at: SIMD3(0, 1.7, 0))

    /// Perspective-projected screen position (x to the right, y up). Points behind the camera sort last.
    public func project(_ p: SIMD3<Double>) -> SIMD2<Double> {
        let d = p - position
        let depth = simd_dot(d, forward)
        guard depth > 1e-6 else { return SIMD2(.infinity, .infinity) }
        return SIMD2(simd_dot(d, right) / depth, simd_dot(d, up) / depth)
    }
}

/// Ways to order fixtures for phasers and groups. Directions are as seen from the audience.
public enum FixtureOrder: String, CaseIterable, Sendable {
    case leftToRight = "Izquierda → derecha"
    case rightToLeft = "Derecha → izquierda"
    case backToFront = "Fondo → frente"
    case frontToBack = "Frente → fondo"
    case bottomToTop = "Abajo → arriba"
    case topToBottom = "Arriba → abajo"
    case centerOut = "Centro → afuera"
    case outsideIn = "Afuera → centro"
    case clockwise = "Circular horario"
    case counterClockwise = "Circular antihorario"
    case viewerLeftToRight = "Visor: izquierda → derecha"
    case viewerRightToLeft = "Visor: derecha → izquierda"
    case viewerTopToBottom = "Visor: arriba → abajo"
    case reversed = "Invertir orden actual"

    public var usesViewer: Bool {
        self == .viewerLeftToRight || self == .viewerRightToLeft || self == .viewerTopToBottom
    }

    /// Returns `fixtures`' ids in the new order. `viewer` is used by the viewer orders (audience view if nil).
    /// Ties keep their previous relative order, so sorting twice refines (e.g. by depth, then left → right).
    public func apply(to fixtures: [Fixture], viewer: ViewerFrame? = nil) -> [UUID] {
        let eps = 0.01
        func sorted(by key: (Fixture) -> Double) -> [UUID] {
            fixtures.enumerated()
                .sorted { a, b in
                    let ka = key(a.element), kb = key(b.element)
                    return abs(ka - kb) > eps ? ka < kb : a.offset < b.offset
                }
                .map(\.element.id)
        }
        let center = fixtures.isEmpty ? SIMD3<Double>.zero
            : fixtures.map(\.position.simd).reduce(.zero, +) / Double(fixtures.count)
        func flatDistance(_ f: Fixture) -> Double {
            let d = f.position.simd - center
            return (d.x * d.x + d.z * d.z).squareRoot()
        }
        /// Seen from above, starting upstage (the back), going clockwise.
        func angle(_ f: Fixture) -> Double {
            let d = f.position.simd - center
            let a = atan2(d.z, d.x) + .pi / 2
            return a < 0 ? a + 2 * .pi : a
        }
        let view = viewer ?? .audience

        switch self {
        case .leftToRight: return sorted { $0.position.x }
        case .rightToLeft: return sorted { -$0.position.x }
        case .backToFront: return sorted { $0.position.z }
        case .frontToBack: return sorted { -$0.position.z }
        case .bottomToTop: return sorted { $0.position.y }
        case .topToBottom: return sorted { -$0.position.y }
        case .centerOut: return sorted(by: flatDistance)
        case .outsideIn: return sorted { -flatDistance($0) }
        case .clockwise: return sorted(by: angle)
        case .counterClockwise: return sorted { -angle($0) }
        case .viewerLeftToRight: return sorted { view.project($0.position.simd).x }
        case .viewerRightToLeft: return sorted { -view.project($0.position.simd).x }
        case .viewerTopToBottom: return sorted { -view.project($0.position.simd).y }
        case .reversed: return fixtures.reversed().map(\.id)
        }
    }
}
