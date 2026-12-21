import AppKit
import FotonCore
import SceneKit
import SwiftUI
import simd

/// Camera shortcuts of the 3D view.
enum CameraPreset: String, CaseIterable {
    case front = "Frente", foh = "FOH", top = "Planta", side = "Lateral", fit = "Encuadrar"

    var icon: String {
        switch self {
        case .front: "rectangle.portrait"
        case .foh: "person.and.background.dotted"
        case .top: "square.grid.3x3"
        case .side: "rectangle.lefthalf.inset.filled"
        case .fit: "arrow.up.left.and.arrow.down.right"
        }
    }
}

/// How much the 3D view may cost. Lower settings keep the rest of Foton (and the output) smooth.
enum PrevisQuality: String, CaseIterable {
    case low = "Baja", medium = "Media", high = "Alta"

    /// SceneKit's frame cap.
    var fps: Int { switch self { case .low: 24; case .medium: 30; case .high: 60 } }
    /// How often fixtures are copied into the scene.
    var syncRate: Double { switch self { case .low: 15; case .medium: 25; case .high: 30 } }
    var antialiasing: SCNAntialiasingMode { switch self { case .low: .none; case .medium: .multisampling2X; case .high: .multisampling4X } }
    /// Real spotlights on the floor (beams always draw); SceneKit gets slow with many.
    var lightBudget: Int { switch self { case .low: 0; case .medium: 12; case .high: 40 } }
    /// HDR is what makes bloom possible.
    var hdr: Bool { self != .low }

    var detail: String {
        switch self {
        case .low: "24 fps, sin antialias ni bloom, solo haces (sin luz en el piso)"
        case .medium: "30 fps, antialias 2×, hasta 12 luces en el piso"
        case .high: "60 fps, antialias 4×, bloom, hasta 40 luces en el piso"
        }
    }
}

struct CameraRequest: Equatable {
    let id = UUID()
    let preset: CameraPreset
}

/// 3D previs: venue, models, fixtures with volumetric beams (one per subfixture), gobos and haze.
/// Each 3D cell of the workspace keeps its own camera.
struct Stage3DView: View {
    let controller: ShowController
    var cellID: UUID?
    @AppStorage("previsHaze") private var haze = 0.5
    @AppStorage("previsBloom") private var bloom = true
    @AppStorage("previsQuality") private var quality = PrevisQuality.medium
    @State private var request: CameraRequest?

    var body: some View {
        SceneRepresentable(controller: controller, cellID: cellID, haze: haze, bloom: bloom, quality: quality, request: request)
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    Image(systemName: "cloud.fog").foregroundStyle(.secondary)
                    Slider(value: $haze, in: 0...1).frame(width: 80)
                        .help("Humo: cuánto se ven los haces en el aire")
                    Toggle(isOn: $bloom) { Image(systemName: "sparkles") }
                        .toggleStyle(.button)
                        .disabled(!quality.hdr)
                        .help("Bloom: brillo alrededor de las fuentes")
                    Menu {
                        Picker("Calidad", selection: $quality) {
                            ForEach(PrevisQuality.allCases, id: \.self) { q in
                                Text("\(q.rawValue) — \(q.detail)").tag(q)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Image(systemName: "gauge.with.dots.needle.50percent")
                    }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Calidad del 3D: \(quality.rawValue). Bájala si STROB3 se siente lento")
                    Divider().frame(height: 16)
                    ForEach(CameraPreset.allCases, id: \.self) { preset in
                        Button { request = CameraRequest(preset: preset) } label: { Image(systemName: preset.icon) }
                            .help("Cámara: \(preset.rawValue)")
                    }
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .padding(6)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 7))
                .padding(8)
            }
    }
}

private struct SceneRepresentable: NSViewRepresentable {
    let controller: ShowController
    let cellID: UUID?
    let haze: Double
    let bloom: Bool
    let quality: PrevisQuality
    let request: CameraRequest?

    func makeCoordinator() -> Coordinator { Coordinator(controller: controller, cellID: cellID) }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.scene
        view.allowsCameraControl = true
        view.backgroundColor = NSColor(white: 0.03, alpha: 1)
        view.pointOfView = context.coordinator.camera
        let click = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.clicked(_:)))
        view.addGestureRecognizer(click)
        context.coordinator.view = view
        context.coordinator.start()
        return view
    }

    func updateNSView(_ nsView: SCNView, context: Context) {
        let c = context.coordinator
        c.haze = haze
        c.bloom = bloom
        c.setQuality(quality)
        if let request, request != c.lastRequest {
            c.lastRequest = request
            c.apply(request.preset)
        }
    }

    static func dismantleNSView(_ nsView: SCNView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject {
        let controller: ShowController
        let cellID: UUID?
        weak var view: SCNView?
        let scene = SCNScene()
        let camera = SCNNode()
        var haze = 0.5
        var bloom = true {
            didSet { camera.camera?.bloomIntensity = bloom && quality.hdr ? 0.9 : 0 }
        }
        private(set) var quality = PrevisQuality.medium
        /// What the scene shows now; when nothing changed the frame is skipped.
        private var syncedFixtures: [Fixture] = []
        private var syncedRevision: Int?
        private var syncedMaster = -1.0
        private var syncedHaze = -1.0
        private var syncedSelection: Set<UUID> = []
        private var syncedMarkers: [Marker] = []
        private var syncedPositions: [UUID: Vec3] = [:]
        private var syncedActiveMarker: UUID?
        var lastRequest: CameraRequest?
        private var markerNodes: [UUID: SCNNode] = [:]
        private var nodes: [UUID: FixtureNodes] = [:]
        private var timer: Timer?
        private let venueNode = SCNNode()
        private var builtVenue: Venue?
        private var modelCache: [String: SCNNode] = [:]
        private var lightsInUse = 0
        private var frames = 0
        private var savedCamera: simd_float4x4?

        /// SceneKit slows down a lot with many lights; beyond this, beams still draw but don't light the floor.
        var lightBudget: Int { quality.lightBudget }
        /// Length used to lay subfixtures along a bar.
        static let barLength = 0.9

        struct Head {
            let pivot: SCNNode
            let beam: SCNNode
            let cone: SCNCone
            let lens: SCNNode
            let light: SCNLight?
            /// Position in the fixture's frame: along the bar (local X) or the strip's line; zero for a single head.
            let local: SIMD3<Double>
            /// Cell number, nil for the whole fixture.
            let cell: Int?
        }

        struct FixtureNodes {
            let root: SCNNode
            let body: SCNNode
            let heads: [Head]
        }

        init(controller: ShowController, cellID: UUID?) {
            self.controller = controller
            self.cellID = cellID
            super.init()
            buildEnvironment()
        }

        func start() {
            setQuality(quality, force: true)
        }

        /// Applies a quality level: frame cap, antialiasing, HDR/bloom, and how many real lights (fixtures
        /// are rebuilt so the light budget takes effect).
        func setQuality(_ q: PrevisQuality, force: Bool = false) {
            guard force || q != quality else { return }
            quality = q
            view?.preferredFramesPerSecond = q.fps
            view?.antialiasingMode = q.antialiasing
            camera.camera?.wantsHDR = q.hdr
            camera.camera?.bloomIntensity = bloom && q.hdr ? 0.9 : 0
            for (_, n) in nodes { remove(n) }
            nodes = [:]
            syncedFixtures = []
            syncedRevision = nil
            lastSync = 0
            timer?.invalidate()
            timer = Timer.commonModes(interval: 1 / q.syncRate) { [weak self] _ in
                MainActor.assumeIsolated { self?.sync() }
            }
            sync()
        }

        func stop() {
            timer?.invalidate()
            saveCamera()
        }

        // MARK: Camera

        private var cameraKey: String? { cellID.map { "camera3d.\($0.uuidString)" } }

        private func restoreCamera() -> Bool {
            guard let key = cameraKey, let values = UserDefaults.standard.array(forKey: key) as? [Float], values.count == 16 else {
                return false
            }
            camera.simdTransform = simd_float4x4(columns: (SIMD4(values[0...3]), SIMD4(values[4...7]),
                                                           SIMD4(values[8...11]), SIMD4(values[12...15])))
            return true
        }

        private func saveCamera() {
            guard let key = cameraKey, let pov = view?.pointOfView else { return }
            let t = pov.simdTransform
            guard t != savedCamera else { return }
            savedCamera = t
            let c = [t.columns.0, t.columns.1, t.columns.2, t.columns.3]
            UserDefaults.standard.set(c.flatMap { [$0.x, $0.y, $0.z, $0.w] }, forKey: key)
        }

        func apply(_ preset: CameraPreset) {
            let v = controller.show.venue
            let b = v.bounds
            let size = max(v.width, v.depth)
            let center = SCNVector3(v.centerX, 1.5, v.centerZ)
            let stage = v.stage.map { SCNVector3($0.x, 1.5 + $0.elevation, $0.z) } ?? center
            let pov = view?.pointOfView ?? camera
            switch preset {
            case .front, .fit:
                pov.position = SCNVector3(v.centerX, max(5, size * 0.35), b.maxZ + size * 0.15)
                pov.look(at: preset == .fit ? center : stage)
            case .foh:
                let foh = v.areas.first { $0.kind == .booth }
                pov.position = SCNVector3(foh?.x ?? v.centerX, 3 + (foh?.elevation ?? 0), foh?.z ?? b.maxZ - 3)
                pov.look(at: stage)
            case .top:
                pov.position = SCNVector3(v.centerX, size * 1.1 + 4, v.centerZ + 0.01)
                pov.look(at: SCNVector3(v.centerX, 0, v.centerZ))
            case .side:
                pov.position = SCNVector3(b.maxX + size * 0.25, max(4, v.height * 0.6), v.centerZ)
                pov.look(at: center)
            }
            saveCamera()
        }

        // MARK: Scene

        private func buildEnvironment() {
            let floor = SCNFloor()
            floor.reflectivity = 0 // a reflective floor renders the scene twice
            floor.firstMaterial?.diffuse.contents = NSColor(white: 0.12, alpha: 1)
            floor.firstMaterial?.lightingModel = .lambert
            scene.rootNode.addChildNode(SCNNode(geometry: floor))
            scene.rootNode.addChildNode(venueNode)
            buildVenue(controller.show.venue)

            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 90
            scene.rootNode.addChildNode(ambient)

            camera.camera = SCNCamera()
            camera.camera?.zFar = 400
            camera.camera?.wantsHDR = true
            camera.camera?.bloomIntensity = 0.9
            camera.camera?.bloomThreshold = 0.92
            camera.camera?.bloomBlurRadius = 12
            scene.rootNode.addChildNode(camera)
            if !restoreCamera() { apply(.fit) }
        }

        /// Zones as geometry: raised decks and booths as boxes, floor zones as tinted plates, trusses hung at
        /// their height; plus the venue's 3D models.
        private func buildVenue(_ venue: Venue) {
            venueNode.childNodes.forEach { $0.removeFromParentNode() }
            builtVenue = venue
            let room = SCNBox(width: venue.width, height: 0.005, length: venue.depth, chamferRadius: 0)
            room.firstMaterial?.diffuse.contents = NSColor(white: 0.18, alpha: 1)
            let roomNode = SCNNode(geometry: room)
            roomNode.position = SCNVector3(venue.centerX, 0.003, venue.centerZ)
            venueNode.addChildNode(roomNode)
            for area in venue.areas {
                let (r, g, b) = area.kind.rgb
                let color = NSColor(red: r, green: g, blue: b, alpha: 1)
                let node: SCNNode
                switch area.kind {
                case .structure:
                    // A truss: a 30 cm box beam along the zone (or a ring for round ones).
                    let geometry: SCNGeometry = area.shape == .ellipse
                        ? SCNTorus(ringRadius: max(area.width, area.depth) / 2, pipeRadius: 0.15)
                        : SCNBox(width: max(area.width, 0.3), height: 0.3, length: max(area.depth, 0.3), chamferRadius: 0)
                    geometry.firstMaterial?.diffuse.contents = NSColor(white: 0.38, alpha: 1)
                    node = SCNNode(geometry: geometry)
                    node.position = SCNVector3(area.x, area.elevation, area.z)
                default:
                    let height = max(area.elevation, 0.01)
                    let geometry: SCNGeometry = area.shape == .ellipse
                        ? SCNCylinder(radius: max(area.width, area.depth) / 2, height: height)
                        : SCNBox(width: area.width, height: height, length: area.depth, chamferRadius: 0)
                    geometry.firstMaterial?.diffuse.contents = area.kind == .stage ? NSColor(white: 0.26, alpha: 1)
                        : color.withAlphaComponent(0.3)
                    geometry.firstMaterial?.lightingModel = .lambert
                    node = SCNNode(geometry: geometry)
                    if area.shape == .ellipse, area.width != area.depth {
                        let m = max(area.width, area.depth)
                        node.scale = SCNVector3(area.width / m, 1, area.depth / m)
                    }
                    node.position = SCNVector3(area.x, height / 2 + 0.006, area.z)
                }
                node.eulerAngles.y = -area.rotation * .pi / 180
                venueNode.addChildNode(node)
            }
            let paths = Set(venue.models.map(\.path))
            modelCache = modelCache.filter { paths.contains($0.key) }
            for model in venue.models {
                guard let source = loadModel(model.path) else { continue }
                let node = source.clone()
                node.scale = SCNVector3(model.scale, model.scale, model.scale)
                node.position = SCNVector3(model.position.x, model.position.y, model.position.z)
                node.simdOrientation = simd_quatf(vector: SIMD4<Float>(Spatial.orientation(model.rotation).vector))
                venueNode.addChildNode(node)
            }
        }

        private func loadModel(_ path: String) -> SCNNode? {
            if let cached = modelCache[path] { return cached }
            guard let scene = try? SCNScene(url: URL(fileURLWithPath: path), options: [.convertToYUp: true]) else { return nil }
            let node = SCNNode()
            for child in scene.rootNode.childNodes { node.addChildNode(child) }
            modelCache[path] = node
            return node
        }

        // MARK: Fixtures

        /// A drawn LED strip: a thin profile along its line and one small emitter per pixel (no beams, no lights).
        private func makeStripNodes(for f: Fixture) -> FixtureNodes {
            let root = SCNNode()
            root.name = f.id.uuidString
            let material = SCNMaterial()
            material.diffuse.contents = NSColor(white: 0.12, alpha: 1)
            let path = (f.stripPath ?? []).map(\.simd)
            var segments: [SCNNode] = []
            for (a, b) in zip(path, path.dropFirst()) {
                let d = simd_distance(a, b)
                guard d > 1e-6 else { continue }
                let geometry = SCNCylinder(radius: 0.012, height: d)
                geometry.materials = [material]
                let node = SCNNode(geometry: geometry)
                node.simdPosition = SIMD3<Float>((a + b) / 2)
                node.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: SIMD3<Float>(simd_normalize(b - a)))
                segments.append(node)
            }
            // The first piece is the body (its shared material shows the selection); the rest hang from the root.
            let body = segments.first ?? SCNNode(geometry: { let g = SCNSphere(radius: 0.02); g.materials = [material]; return g }())
            root.addChildNode(body)
            for node in segments.dropFirst() { root.addChildNode(node) }

            let points = f.cellLocalPoints(barLength: Self.barLength)
            let pitch = LEDStrip.length(f.stripPath ?? []) / Double(max(points.count, 1))
            let size = min(max(pitch * 0.7, 0.008), 0.04)
            var heads: [Head] = []
            for (i, p) in points.enumerated() {
                let pivot = SCNNode()
                pivot.simdPosition = SIMD3<Float>(p)
                let geometry = SCNBox(width: size, height: size, length: size, chamferRadius: size * 0.3)
                geometry.firstMaterial?.lightingModel = .constant
                let lens = SCNNode(geometry: geometry)
                pivot.addChildNode(lens)
                root.addChildNode(pivot)
                heads.append(Head(pivot: pivot, beam: SCNNode(), cone: Self.noBeam, lens: lens, light: nil, local: p, cell: i + 1))
            }
            scene.rootNode.addChildNode(root)
            return FixtureNodes(root: root, body: body, heads: heads)
        }

        /// Stand-in cone for strip pixels, which have no beam.
        private static let noBeam = SCNCone(topRadius: 0, bottomRadius: 0, height: 0)

        private func makeNodes(for f: Fixture) -> FixtureNodes {
            if f.isStrip { return makeStripNodes(for: f) }
            let root = SCNNode()
            root.name = f.id.uuidString
            let offsets = f.cellOffsets(length: Self.barLength)
            let isBar = !offsets.isEmpty || f.isBar
            let bodyGeometry: SCNGeometry
            if isBar {
                bodyGeometry = SCNBox(width: Self.barLength + 0.06, height: 0.1, length: 0.12, chamferRadius: 0.015)
            } else if f.profile.isMovingHead {
                bodyGeometry = SCNBox(width: 0.35, height: 0.12, length: 0.25, chamferRadius: 0.02)
            } else {
                bodyGeometry = SCNCylinder(radius: 0.12, height: 0.25)
            }
            bodyGeometry.firstMaterial?.diffuse.contents = NSColor(white: 0.1, alpha: 1)
            let body = SCNNode(geometry: bodyGeometry)
            root.addChildNode(body)

            let cells: [(offset: Double, cell: Int?)] = offsets.isEmpty ? [(0, nil)] : offsets.enumerated().map { ($1, $0 + 1) }
            var heads: [Head] = []
            for (offset, cell) in cells {
                let pivot = SCNNode()
                pivot.position = SCNVector3(offset, isBar ? -0.06 : (f.profile.isMovingHead ? -0.2 : 0), 0)
                if f.profile.isMovingHead && !isBar {
                    let head = SCNNode(geometry: SCNCylinder(radius: 0.1, height: 0.3))
                    head.geometry?.firstMaterial?.diffuse.contents = NSColor(white: 0.13, alpha: 1)
                    head.position.y = -0.1
                    pivot.addChildNode(head)
                } else if isBar {
                    // A small tilting cell housing.
                    let housing = SCNNode(geometry: SCNBox(width: Self.barLength / Double(max(cells.count, 1)) * 0.85,
                                                           height: 0.06, length: 0.08, chamferRadius: 0.01))
                    housing.geometry?.firstMaterial?.diffuse.contents = NSColor(white: 0.16, alpha: 1)
                    pivot.addChildNode(housing)
                }
                let lens = SCNNode(geometry: SCNCylinder(radius: isBar ? 0.025 : 0.07, height: 0.01))
                lens.geometry?.firstMaterial?.lightingModel = .constant
                lens.position.y = isBar ? -0.035 : -0.15
                pivot.addChildNode(lens)

                let cone = SCNCone(topRadius: 0.02, bottomRadius: 1, height: 1)
                let m = cone.firstMaterial!
                m.lightingModel = .constant
                m.blendMode = .add
                m.writesToDepthBuffer = false
                m.isDoubleSided = true
                m.diffuse.contents = Self.beamGradient
                m.multiply.contents = NSColor.black
                let beam = SCNNode(geometry: cone)
                beam.castsShadow = false
                pivot.addChildNode(beam)

                var light: SCNLight?
                if lightsInUse < lightBudget, cell == nil || cell == 1 {
                    let l = SCNLight()
                    l.type = .spot
                    l.castsShadow = false
                    let lightNode = SCNNode()
                    lightNode.light = l
                    lightNode.eulerAngles.x = -.pi / 2 // spot shines along -Z; turn it to -Y
                    pivot.addChildNode(lightNode)
                    lightsInUse += 1
                    light = l
                }
                root.addChildNode(pivot)
                heads.append(Head(pivot: pivot, beam: beam, cone: cone, lens: lens, light: light, local: SIMD3(offset, 0, 0), cell: cell))
            }
            scene.rootNode.addChildNode(root)
            return FixtureNodes(root: root, body: body, heads: heads)
        }

        private func remove(_ n: FixtureNodes) {
            n.root.removeFromParentNode()
            lightsInUse -= n.heads.filter { $0.light != nil }.count
        }

        /// Bright at the lens, fading towards the far end (SCNCone's texture runs top → bottom).
        static let beamGradient: NSImage = {
            let height = 256
            let image = NSImage(size: NSSize(width: 4, height: height))
            image.lockFocus()
            for y in 0..<height {
                // NSImage y grows upwards; v = 0 is the top of the texture (the lens end of the cone).
                let v = 1 - Double(y) / Double(height - 1)
                let brightness = 0.08 + 0.92 * pow(1 - v, 1.6)
                NSColor(white: brightness, alpha: 1).setFill()
                NSRect(x: 0, y: y, width: 4, height: 1).fill()
            }
            image.unlockFocus()
            return image
        }()

        private var lastSync = 0.0

        func sync() {
            // In Show mode the 3D is a reference, not the design tool: 15 updates a second leave the
            // interface free for the operator.
            let now = ProcessInfo.processInfo.systemUptime
            if controller.workMode == .show, now - lastSync < 1.0 / 15 - 0.004 { return }
            lastSync = now
            let show = controller.show
            if show.venue != builtVenue { buildVenue(show.venue) }
            if let pov = view?.pointOfView {
                let t = pov.simdWorldTransform
                func v(_ c: SIMD4<Float>) -> SIMD3<Double> { SIMD3(Double(c.x), Double(c.y), Double(c.z)) }
                controller.viewer = ViewerFrame(position: v(t.columns.3), right: v(t.columns.0),
                                                up: v(t.columns.1), forward: -v(t.columns.2))
            }
            frames += 1
            if frames % 30 == 0 { saveCamera() }
            let master = controller.blackout ? 0 : controller.grandMaster
            let selection = controller.selection
            let lightingChanged = master != syncedMaster || haze != syncedHaze
            let fixturesChanged = controller.outputRevision != syncedRevision
            let markersChanged = syncedMarkers != show.markers || syncedPositions != controller.markerPositions
                || syncedActiveMarker != controller.activeMarkerID
            guard fixturesChanged || lightingChanged || selection != syncedSelection || markersChanged else { return }

            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            defer { SCNTransaction.commit() }
            if markersChanged {
                updateMarkers(show.markers)
                syncedMarkers = show.markers
                syncedPositions = controller.markerPositions
                syncedActiveMarker = controller.activeMarkerID
            }
            guard fixturesChanged || lightingChanged || selection != syncedSelection else { return }
            let fixtures = controller.outputFixtures
            let reordered = fixturesChanged && !fixtures.elementsEqual(syncedFixtures, by: { $0.id == $1.id })
            var previous: [UUID: Fixture] = [:]
            if reordered {
                previous = Dictionary(syncedFixtures.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let ids = Set(fixtures.map(\.id))
                for (id, n) in nodes where !ids.contains(id) {
                    remove(n)
                    nodes[id] = nil
                }
            }
            let hazeLevel = haze
            for (index, f) in fixtures.enumerated() {
                let old = reordered ? previous[f.id] : syncedFixtures[index]
                let selected = selection.contains(f.id)
                let delta = PrevisDelta.changes(from: old, to: f, selectionChanged: selected != syncedSelection.contains(f.id),
                                                lightingChanged: lightingChanged)
                guard !delta.isEmpty else { continue }
                if delta.contains(.rebuild), let old = nodes.removeValue(forKey: f.id) { remove(old) }
                let n: FixtureNodes
                if let existing = nodes[f.id] { n = existing }
                else {
                    n = makeNodes(for: f)
                    nodes[f.id] = n
                }
                if delta.contains(.selection) {
                    n.body.geometry?.firstMaterial?.emission.contents =
                        selected ? NSColor.controlAccentColor.withAlphaComponent(0.6) : NSColor.black
                }
                guard delta.contains(.aim) || delta.contains(.appearance) else { continue }
                let orientation = delta.contains(.aim) ? Spatial.orientation(f.rotation) : nil
                if delta.contains(.mount), let orientation {
                    n.root.simdPosition = SIMD3<Float>(f.position.simd)
                    n.root.simdOrientation = simd_quatf(vector: SIMD4<Float>(orientation.vector))
                }
                if f.isStrip {
                    guard delta.contains(.appearance) else { continue }
                    for head in n.heads {
                        let rgb = f.stripPixelColor(cell: head.cell ?? 1) * master
                        head.lens.geometry?.firstMaterial?.diffuse.contents = NSColor(red: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
                    }
                    continue
                }
                let mode = f.mode
                let hasMaster = mode.hasMasterDimmer
                let hasColor = delta.contains(.appearance) && (mode.has(.red) || mode.has(.cyan))
                let slope = orientation == nil ? 0 : tan(f.beamAngle * .pi / 360)
                let gobo = delta.contains(.appearance) ? f.goboIndex : nil
                for head in n.heads {
                    let cellState = head.cell.flatMap { f.state.cells[$0] }
                    if let orientation {
                        // Same logic as the DMX output: per-cell values, else the whole fixture.
                        let logicalPan = cellState?.pan ?? f.state.pan
                        let logicalTilt = cellState?.tilt ?? f.state.tilt
                        let pan = f.invertPan ? -logicalPan : logicalPan
                        let tilt = f.invertTilt ? -logicalTilt : logicalTilt
                        let local = Spatial.localDirection(pan: pan, tilt: tilt)
                        head.pivot.simdOrientation = simd_quatf(from: SIMD3(0, -1, 0), to: SIMD3<Float>(local))

                        // Beam length: until it hits the floor, else 14 m.
                        let worldDir = orientation.act(local)
                        let origin = f.position.simd + orientation.act(head.local)
                        let length = worldDir.y < -0.01 ? min(origin.y / -worldDir.y, 60) : 14
                        head.cone.height = CGFloat(length)
                        head.cone.bottomRadius = CGFloat(length * slope)
                        head.beam.position = SCNVector3(0, -length / 2, 0)
                        if let light = head.light {
                            light.spotOuterAngle = CGFloat(f.beamAngle)
                            light.spotInnerAngle = CGFloat(f.beamAngle * 0.6)
                        }
                    }
                    guard delta.contains(.appearance) else { continue }
                    let cellLevel = head.cell.map { _ in cellState?.values[.intensity] ?? (hasMaster ? 1 : f.state[.intensity]) }
                    let level = (head.cell == nil ? f.state[.intensity]
                                 : (hasMaster ? f.state[.intensity] * (cellLevel ?? 1) : cellLevel ?? 0)) * master
                    let rgb = hasColor
                        ? SIMD3(f.state.value(.red, cell: head.cell), f.state.value(.green, cell: head.cell), f.state.value(.blue, cell: head.cell))
                        : SIMD3(1, 0.92, 0.75)
                    let beamScale = level * hazeLevel * (head.cell == nil ? 0.5 : 0.35)
                    head.beam.isHidden = beamScale < 0.004
                    head.cone.firstMaterial?.multiply.contents = NSColor(red: rgb.x * beamScale, green: rgb.y * beamScale,
                                                                        blue: rgb.z * beamScale, alpha: 1)
                    head.lens.geometry?.firstMaterial?.diffuse.contents = NSColor(red: rgb.x * level, green: rgb.y * level,
                                                                                  blue: rgb.z * level, alpha: 1)
                    if let light = head.light {
                        light.color = NSColor(red: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
                        // A bar's single light stands for all its cells.
                        light.intensity = CGFloat(level * (head.cell == nil ? 1500 : 900))
                        if let gobo {
                            if light.gobo?.contents == nil || (light.gobo?.contents as? NSImage) !== Gobo.image(gobo) {
                                light.gobo?.contents = Gobo.image(gobo)
                                light.gobo?.intensity = 1
                            }
                        } else if light.gobo?.contents != nil {
                            light.gobo?.contents = nil
                        }
                    }
                }
            }
            syncedFixtures = fixtures
            syncedRevision = controller.outputRevision
            syncedSelection = selection
            syncedMaster = master
            syncedHaze = haze
        }

        private func updateMarkers(_ markers: [Marker]) {
            for marker in markers {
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
            let markerIDs = Set(markers.map(\.id))
            for (id, node) in markerNodes where !markerIDs.contains(id) {
                node.removeFromParentNode()
                markerNodes[id] = nil
            }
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

/// Procedural gobo patterns for the 3D view (no gobo images ship with fixture profiles).
enum Gobo {
    private static var cache: [Int: NSImage] = [:]

    static func image(_ index: Int) -> NSImage {
        let kind = (index - 1) % 6
        if let cached = cache[kind] { return cached }
        let size = 256.0
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()
        NSColor.black.setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        NSColor.white.setFill()
        let c = NSPoint(x: size / 2, y: size / 2)
        func circle(_ x: Double, _ y: Double, _ r: Double) {
            NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: r * 2, height: r * 2)).fill()
        }
        switch kind {
        case 0: // ring of dots
            for i in 0..<10 {
                let a = Double(i) / 10 * 2 * .pi
                circle(c.x + cos(a) * 80, c.y + sin(a) * 80, 16)
            }
        case 1: // bars
            for i in 0..<6 { NSRect(x: 30 + Double(i) * 34, y: 30, width: 16, height: size - 60).fill() }
        case 2: // star
            let path = NSBezierPath()
            for i in 0..<10 {
                let r = i % 2 == 0 ? 110.0 : 40.0
                let a = Double(i) / 10 * 2 * .pi + .pi / 2
                let p = NSPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
                i == 0 ? path.move(to: p) : path.line(to: p)
            }
            path.close()
            path.fill()
        case 3: // breakup
            var seed: UInt64 = 7
            for _ in 0..<40 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let x = Double(seed >> 40 & 0xFF), y = Double(seed >> 48 & 0xFF), r = Double(seed >> 56 & 0x1F) + 6
                circle(x, y, r)
            }
        case 4: // cone of rays
            for i in 0..<8 {
                let a = Double(i) / 8 * 2 * .pi
                let path = NSBezierPath()
                path.move(to: c)
                path.line(to: NSPoint(x: c.x + cos(a - 0.12) * 128, y: c.y + sin(a - 0.12) * 128))
                path.line(to: NSPoint(x: c.x + cos(a + 0.12) * 128, y: c.y + sin(a + 0.12) * 128))
                path.close()
                path.fill()
            }
        default: // concentric rings
            for r in stride(from: 120.0, through: 20, by: -40) {
                circle(c.x, c.y, r)
                NSColor.black.setFill()
                circle(c.x, c.y, r - 14)
                NSColor.white.setFill()
            }
        }
        image.unlockFocus()
        cache[kind] = image
        return image
    }
}
