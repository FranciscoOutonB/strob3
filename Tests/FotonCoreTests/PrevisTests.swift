import Foundation
import Testing
@testable import FotonCore

@Suite struct PrevisTests {
    @Test func updatesOnlyTheAffectedProperties() {
        let original = Fixture(name: "Spot", profile: BuiltInLibrary.movingSpot)
        func changes(_ fixture: Fixture, selection: Bool = false, lighting: Bool = false) -> PrevisDelta {
            .changes(from: original, to: fixture, selectionChanged: selection, lightingChanged: lighting)
        }
        #expect(changes(original).isEmpty)
        #expect(changes(original, selection: true) == .selection)
        #expect(changes(original, lighting: true) == .appearance)
        var f = original
        f.state.pan = 20
        #expect(changes(f) == .aim)
        f.state[.intensity] = 0.37
        #expect(changes(f) == [.aim, .appearance])
        f = original
        f.position.y += 3
        #expect(changes(f) == [.mount, .aim])
        f = original
        f.state.raw["Gobo"] = 120
        #expect(changes(f) == .appearance)
        f.profile.modes[0].channels.removeLast()
        #expect(changes(f) == .all)
        #expect(PrevisDelta.changes(from: nil, to: original, selectionChanged: false, lightingChanged: false) == .all)
    }

    @Test func barColorAndCellTiltAreIndependent() {
        var bar = Fixture(name: "Bar", profile: BuiltInLibrary.tiltBar12)
        bar.state.cells[1] = CellValues()
        var edited = bar
        edited.state.cells[1]?.values[.red] = 1
        let color = PrevisDelta.changes(from: bar, to: edited, selectionChanged: false, lightingChanged: false)
        #expect(color == .appearance)
        edited.state.cells[1]?.tilt = 45
        let tilt = PrevisDelta.changes(from: bar, to: edited, selectionChanged: false, lightingChanged: false)
        #expect(tilt.contains(.aim))
        edited.stripPath = [.zero, Vec3(2, 0, 0)]
        #expect(PrevisDelta.changes(from: bar, to: edited, selectionChanged: false, lightingChanged: false) == .all)
    }

    @Test func labelsRespectThresholdAcrossGridBoundaries() {
        #expect(!PlanSpacing.crowded([], below: 70))
        #expect(!PlanSpacing.crowded([.zero, CGPoint(x: 42, y: 56)], below: 70))
        #expect(PlanSpacing.crowded([CGPoint(x: -1, y: 69), CGPoint(x: 1, y: 70)], below: 70))
        #expect(PlanSpacing.crowded([.zero, .zero], below: 70))
        let grid = (0..<1000).map { CGPoint(x: ($0 % 40) * 80, y: ($0 / 40) * 80) }
        #expect(!PlanSpacing.crowded(grid, below: 70))
        #expect(PlanSpacing.crowded(grid + [CGPoint(x: 3120, y: 1921)], below: 70))
    }
}
