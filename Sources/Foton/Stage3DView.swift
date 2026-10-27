import FotonCore
import SceneKit
import SwiftUI
import simd

/// SceneKit visualizer. Nodes are synced from the controller on a timer so the 40 Hz engine
/// doesn't force SwiftUI to rebuild the view.
struct Stage3DView: NSViewRepresentable {
    let controller: ShowController

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.scene
        view.allowsCameraControl = true
        view.preferredFramesPerSecond = 60
        view.backgroundColor = NSColor(white: 0.04, alpha: 1)
        view.antialiasingMode = .multisampling4X
        view.pointOfView = context.coordinator.camera
        let click = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.clicked(_:)))
        view.addGestureRecognizer(click)
        context.coordinator.view = view
        context.coordinator.start()
        return view
    }

    func updateNSView(_ nsView: SCNView, context: Context) {}

    static func dismantleNSView(_ nsView: SCNView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject {
        let controller: ShowController
        weak var view: SCNView?
        let scene = SCNScene()
        let camera = SCNNode()
        private var markerNodes: [UUID: SCNNode] = [:]
        private var nodes: [UUID: FixtureNodes] = [:]
        private var timer: Timer?

        struct FixtureNodes {
            let root: SCNNode
            let body: SCNNode
            let pivot: SCNNode
            let beam: SCNNode
            let cone: SCNCone
            let light: SCNLight
        }

        init(controller: ShowController) {
            self.controller = controller
            super.init()
            buildEnvironment()
        }

        func start() {
            sync()
            timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            }
        }

        func stop() { timer?.invalidate() }

        private func buildEnvironment() {
            let floor = SCNFloor()
            floor.reflectivity = 0 // a reflective floor renders the scene twice
            floor.firstMaterial?.diffuse.contents = NSColor(white: 0.18, alpha: 1)
            floor.firstMaterial?.lightingModel = .lambert
            scene.rootNode.addChildNode(SCNNode(geometry: floor))

            let show = controller.show
            let stage = SCNBox(width: show.stageWidth, height: 0.02, length: show.stageDepth, chamferRadius: 0)
            stage.firstMaterial?.diffuse.contents = NSColor(white: 0.25, alpha: 1)
            let stageNode = SCNNode(geometry: stage)
            stageNode.position.y = 0.01
            scene.rootNode.addChildNode(stageNode)

            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 120
            scene.rootNode.addChildNode(ambient)

            camera.camera = SCNCamera()
            camera.camera?.zFar = 200
            camera.camera?.wantsHDR = true
            camera.camera?.bloomIntensity = 0.6
            camera.position = SCNVector3(0, 6, 16)
            camera.look(at: SCNVector3(0, 2, 0))
            scene.rootNode.addChildNode(camera)

        }

        private func makeNodes(for f: Fixture) -> FixtureNodes {
            let root = SCNNode()
            let bodyGeometry: SCNGeometry = f.profile.isMovingHead
                ? SCNBox(width: 0.35, height: 0.12, length: 0.25, chamferRadius: 0.02)
                : SCNCylinder(radius: 0.12, height: 0.25)
            bodyGeometry.firstMaterial?.diffuse.contents = NSColor(white: 0.12, alpha: 1)
            let body = SCNNode(geometry: bodyGeometry)
            root.addChildNode(body)

            let pivot = SCNNode()
            if f.profile.isMovingHead {
                let head = SCNNode(geometry: SCNCylinder(radius: 0.1, height: 0.3))
                head.geometry?.firstMaterial?.diffuse.contents = NSColor(white: 0.15, alpha: 1)
                head.position.y = -0.1
                pivot.addChildNode(head)
            }
            pivot.position.y = f.profile.isMovingHead ? -0.2 : 0
            root.addChildNode(pivot)

            let cone = SCNCone(topRadius: 0.02, bottomRadius: 1, height: 1)
            let m = cone.firstMaterial!
            m.lightingModel = .constant
            m.blendMode = .add
            m.writesToDepthBuffer = false
            m.isDoubleSided = true
            m.diffuse.contents = NSColor.black
            let beam = SCNNode(geometry: cone)
            beam.castsShadow = false
            pivot.addChildNode(beam)

            let light = SCNLight()
            light.type = .spot
            light.castsShadow = false
            let lightNode = SCNNode()
            lightNode.light = light
            lightNode.eulerAngles.x = -.pi / 2 // spot shines along -Z; turn it to -Y
            pivot.addChildNode(lightNode)

            scene.rootNode.addChildNode(root)
            root.name = f.id.uuidString
            return FixtureNodes(root: root, body: body, pivot: pivot, beam: beam, cone: cone, light: light)
        }

        func sync() {
            if let camera = view?.pointOfView {
                let t = camera.simdWorldTransform
                func v(_ c: SIMD4<Float>) -> SIMD3<Double> { SIMD3(Double(c.x), Double(c.y), Double(c.z)) }
                controller.viewer = ViewerFrame(position: v(t.columns.3), right: v(t.columns.0),
                                                up: v(t.columns.1), forward: -v(t.columns.2))
            }
            let show = controller.show
            let master = controller.blackout ? 0 : controller.grandMaster
            let fixtures = controller.outputFixtures
            let ids = Set(fixtures.map(\.id))
            for (id, n) in nodes where !ids.contains(id) {
                n.root.removeFromParentNode()
                nodes[id] = nil
            }
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            for marker in show.markers {
                let node = markerNodes[marker.id] ?? {
                    let n = SCNNode(geometry: SCNSphere(radius: 0.08))
                    n.name = nil
                    scene.rootNode.addChildNode(n)
                    markerNodes[marker.id] = n
                    return n
                }()
                node.geometry?.firstMaterial?.emission.contents = NSColor(hue: marker.hue, saturation: 0.9, brightness: 1, alpha: 1)
                node.scale = marker.id == controller.activeMarkerID ? SCNVector3(1.6, 1.6, 1.6) : SCNVector3(1, 1, 1)
                let p = controller.markerPositions[marker.id] ?? marker.spatial.center
                node.position = SCNVector3(p.x, p.y, p.z)
            }
            let markerIDs = Set(show.markers.map(\.id))
            for (id, node) in markerNodes where !markerIDs.contains(id) {
                node.removeFromParentNode()
                markerNodes[id] = nil
            }

            for f in fixtures {
                let n = nodes[f.id] ?? makeNodes(for: f)
                nodes[f.id] = n
                n.root.simdPosition = SIMD3<Float>(f.position.simd)
                n.root.simdOrientation = simd_quatf(vector: SIMD4<Float>(Spatial.orientation(f.rotation).vector))
                let local = Spatial.localDirection(pan: f.physicalPan, tilt: f.physicalTilt)
                n.pivot.simdOrientation = simd_quatf(from: SIMD3(0, -1, 0), to: SIMD3<Float>(local))

                // Beam length: until it hits the floor, else 12 m.
                let dir = Spatial.beamDirection(of: f)
                let length = dir.y < -0.01 ? min(f.position.y / -dir.y, 40) : 12
                let half = f.beamAngle / 2 * .pi / 180
                n.cone.height = CGFloat(length)
                n.cone.bottomRadius = CGFloat(length * tan(half))
                n.beam.position = SCNVector3(0, -length / 2, 0)

                let level = f.state[.intensity] * master
                let rgb = f.mode.has(.red) || f.mode.has(.cyan)
                    ? SIMD3(f.state[.red], f.state[.green], f.state[.blue]) : SIMD3(1, 0.92, 0.75)
                let color = NSColor(red: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
                n.cone.firstMaterial?.diffuse.contents = NSColor(red: rgb.x * level * 0.35, green: rgb.y * level * 0.35,
                                                                 blue: rgb.z * level * 0.35, alpha: 1)
                n.light.color = color
                n.light.intensity = CGFloat(level * 1500)
                n.light.spotOuterAngle = CGFloat(f.beamAngle)
                n.light.spotInnerAngle = CGFloat(f.beamAngle * 0.6)
                n.body.geometry?.firstMaterial?.emission.contents =
                    controller.selection.contains(f.id) ? NSColor.controlAccentColor.withAlphaComponent(0.6) : NSColor.black
            }
            SCNTransaction.commit()
        }

        @objc func clicked(_ gesture: NSClickGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            let point = gesture.location(in: view)
            let hits = view.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue])
            for hit in hits where !(hit.node.geometry is SCNCone) {
                var node: SCNNode? = hit.node
                while let current = node, current.name == nil { node = current.parent }
                if let name = node?.name, let id = UUID(uuidString: name) {
                    if NSEvent.modifierFlags.contains(.shift) {
                        controller.selection.formSymmetricDifference([id])
                    } else {
                        controller.selection = [id]
                    }
                    return
                }
            }
            // Clicking the floor with ⌥ moves the active marker there.
            if NSEvent.modifierFlags.contains(.option), let floor = hits.first(where: { $0.node.geometry is SCNFloor || $0.node.geometry is SCNBox }),
               var center = controller.activeMarker?.spatial.center {
                center.x = Double(floor.worldCoordinates.x)
                center.z = Double(floor.worldCoordinates.z)
                controller.setMarkerCenter(controller.activeMarkerID, center)
            }
        }
    }
}
