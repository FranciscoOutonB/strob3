import FotonCore
import SceneKit
import SwiftUI

// Minimal host. No device services, DMX output, saved shows or window.
enum WorkMode { case show, design }
@MainActor final class ShowController {
    var show = Show()
    var workMode = WorkMode.design
    var viewer = ViewerFrame.audience
    var blackout = false
    var grandMaster = 1.0
    var outputFixtures: [Fixture] = []
    var outputRevision = 0
    var markerPositions: [UUID: Vec3] = [:]
    var activeMarkerID = Marker.mainID
    var activeMarker: Marker? { show.markers.first }
    var selection = Set<UUID>()
    func setMarkerCenter(_ id: UUID, _ center: Vec3) {}
}

@main struct Check {
    @MainActor static func main() {
        let c = ShowController()
        let spot = BuiltInLibrary.profiles.first { $0.isMovingHead }!
        for i in 0..<1000 {
            var fixture = Fixture(name: "Test", profile: spot, position: Vec3(Double(i % 40), 5, Double(i / 40)))
            fixture.state[.intensity] = 0.7
            c.outputFixtures.append(fixture)
        }
        let coordinator = SceneRepresentable.Coordinator(controller: c, cellID: nil)
        coordinator.sync()
        let root = coordinator.scene.rootNode
        precondition(root.childNodes.filter { $0.name != nil }.count >= 1000)
        let id0 = c.outputFixtures[0].id
        let node = root.childNode(withName: id0.uuidString, recursively: true)!
        let beam = node.childNodes.compactMap { $0.childNodes.first { $0.geometry is SCNCone } }.first!
        let originalHeight = (beam.geometry as! SCNCone).height
        for count in [1, 1000] {
            var times: [Double] = []
            for frame in 0..<31 {
                for i in 0..<count { c.outputFixtures[i].state.tilt = Double(frame) }
                c.outputRevision += 1
                let start = ProcessInfo.processInfo.systemUptime
                coordinator.sync()
                times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            }
            print("moving", count, "medianMS", times.sorted()[15])
        }
        precondition((beam.geometry as! SCNCone).height > originalHeight)
        c.selection = [id0]
        coordinator.sync()
        precondition(node.childNodes.first?.geometry?.firstMaterial?.emission.contents as? NSColor != NSColor.black)
        c.blackout = true
        coordinator.sync()
        precondition(beam.isHidden)
        c.blackout = false
        coordinator.sync()
        precondition(!beam.isHidden)
        c.markerPositions[Marker.mainID] = Vec3(1, 1, 0)
        coordinator.sync()
        c.markerPositions[Marker.mainID] = Vec3(3, 1, 0)
        coordinator.sync()
        precondition(root.childNodes.first { $0.geometry is SCNSphere }?.position.x == 3)
        c.outputFixtures.reverse()
        c.outputRevision += 1
        coordinator.sync()
        let id = c.outputFixtures.removeLast().id
        c.outputRevision += 1
        coordinator.sync()
        precondition(root.childNode(withName: id.uuidString, recursively: true) == nil)
    }
}
